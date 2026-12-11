use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::{PlecError, PlecResult};
use crate::model::ObjectType;
use crate::vault::write_atomic;

pub(crate) const LOG_FILE_NAME: &str = "log.jsonl";
const CHANGES_FOLDER_NAME: &str = "changes";
const MOST_ENTRIES_KEPT: usize = 500;
const ENTRIES_KEPT_AFTER_PRUNING: usize = 300;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActivityAction {
    Created,
    Imported,
    Updated,
    Linked,
    Unlinked,
    Trashed,
    Restored,
    BoardCreated,
    BoardChanged,
    BoardRenamed,
    BoardTrashed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SubjectKind {
    Paper,
    Concept,
    Idea,
    Direction,
    Board,
    Object,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActivityEntry {
    pub id: String,
    pub time: String,
    pub actor: String,
    pub session: String,
    pub action: ActivityAction,
    pub subject: String,
    pub subject_kind: SubjectKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subject_type: Option<ObjectType>,
    pub object_id: Option<String>,
    pub path: String,
    pub file_count: u32,
    #[serde(default)]
    pub undone: bool,
}

impl ActivityEntry {
    pub fn object_type(&self) -> Option<ObjectType> {
        match self.subject_kind {
            SubjectKind::Paper => Some(ObjectType::PAPER),
            SubjectKind::Concept => Some(ObjectType::CONCEPT),
            SubjectKind::Idea => Some(ObjectType::IDEA),
            SubjectKind::Direction => Some(ObjectType::DIRECTION),
            SubjectKind::Board => None,
            SubjectKind::Object => self.subject_type.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileChange {
    pub path: String,
    pub before: Option<String>,
    pub after: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct UndoSummary {
    pub undone: u32,
    pub skipped: u32,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum LogLine {
    Entry(ActivityEntry),
    Undone(String),
}

pub struct ActivityLog {
    folder: PathBuf,
}

impl ActivityLog {
    pub fn new(folder: impl Into<PathBuf>) -> Self {
        Self {
            folder: folder.into(),
        }
    }

    fn log_file(&self) -> PathBuf {
        self.folder.join(LOG_FILE_NAME)
    }

    fn changes_file(&self, id: &str) -> PathBuf {
        self.folder
            .join(CHANGES_FOLDER_NAME)
            .join(format!("{id}.json"))
    }

    fn append_line(&self, line: &LogLine) -> PlecResult<()> {
        fs::create_dir_all(&self.folder)?;
        let mut text = serde_json::to_string(line)?;
        text.push('\n');
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.log_file())?;
        file.write_all(text.as_bytes())?;
        Ok(())
    }

    fn read_oldest_first(&self) -> Vec<ActivityEntry> {
        let Ok(text) = fs::read_to_string(self.log_file()) else {
            return Vec::new();
        };
        let mut entries: Vec<ActivityEntry> = Vec::new();
        for line in text.lines() {
            match serde_json::from_str::<LogLine>(line) {
                Ok(LogLine::Entry(entry)) => entries.push(entry),
                Ok(LogLine::Undone(id)) => {
                    if let Some(entry) = entries.iter_mut().find(|entry| entry.id == id) {
                        entry.undone = true;
                    }
                }
                Err(_) => {}
            }
        }
        entries
    }

    pub fn append(&self, entry: &ActivityEntry, files: &[FileChange]) -> PlecResult<()> {
        let changes = serde_json::to_vec(files)?;
        write_atomic(&self.changes_file(&entry.id), &changes)?;
        self.append_line(&LogLine::Entry(entry.clone()))?;
        self.prune()
    }

    fn prune(&self) -> PlecResult<()> {
        let entries = self.read_oldest_first();
        if entries.len() <= MOST_ENTRIES_KEPT {
            return Ok(());
        }
        let dropped = entries.len() - ENTRIES_KEPT_AFTER_PRUNING;
        let mut text = String::new();
        for entry in &entries[dropped..] {
            text.push_str(&serde_json::to_string(&LogLine::Entry(entry.clone()))?);
            text.push('\n');
        }
        write_atomic(&self.log_file(), text.as_bytes())?;
        for entry in &entries[..dropped] {
            let _ = fs::remove_file(self.changes_file(&entry.id));
        }
        Ok(())
    }

    pub fn list(&self, limit: usize) -> Vec<ActivityEntry> {
        let mut entries = self.read_oldest_first();
        entries.reverse();
        entries.truncate(limit);
        entries
    }

    pub fn find(&self, id: &str) -> PlecResult<ActivityEntry> {
        self.read_oldest_first()
            .into_iter()
            .find(|entry| entry.id == id)
            .ok_or_else(|| PlecError::not_found(format!("activity entry '{id}'")))
    }

    pub fn session_newest_first(&self, session: &str) -> Vec<ActivityEntry> {
        let mut entries: Vec<ActivityEntry> = self
            .read_oldest_first()
            .into_iter()
            .filter(|entry| entry.session == session)
            .collect();
        entries.reverse();
        entries
    }

    pub fn changes(&self, id: &str) -> PlecResult<Vec<FileChange>> {
        let bytes = fs::read(self.changes_file(id)).map_err(|_| {
            PlecError::not_found(format!("the saved state of activity entry '{id}'"))
        })?;
        Ok(serde_json::from_slice(&bytes)?)
    }

    pub fn mark_undone(&self, id: &str) -> PlecResult<()> {
        self.append_line(&LogLine::Undone(id.to_owned()))
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum FileState {
    Absent,
    Text(String),
    NotText,
}

impl FileState {
    pub fn read(file: &Path) -> Self {
        match fs::read(file) {
            Ok(bytes) => String::from_utf8(bytes).map_or(FileState::NotText, FileState::Text),
            Err(_) => FileState::Absent,
        }
    }

    pub fn of(text: &Option<String>) -> Self {
        text.clone().map_or(FileState::Absent, FileState::Text)
    }

    pub fn into_text(self) -> Option<Option<String>> {
        match self {
            FileState::Absent => Some(None),
            FileState::Text(text) => Some(Some(text)),
            FileState::NotText => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(id: &str, session: &str) -> ActivityEntry {
        ActivityEntry {
            id: id.to_owned(),
            time: "2026-12-06T10:00:00Z".to_owned(),
            actor: "Claude Desktop".to_owned(),
            session: session.to_owned(),
            action: ActivityAction::Created,
            subject: "A paper".to_owned(),
            subject_kind: SubjectKind::Paper,
            subject_type: None,
            object_id: Some("object".to_owned()),
            path: "Papers/A paper.md".to_owned(),
            file_count: 1,
            undone: false,
        }
    }

    fn change() -> Vec<FileChange> {
        vec![FileChange {
            path: "Papers/A paper.md".to_owned(),
            before: None,
            after: Some("text".to_owned()),
        }]
    }

    #[test]
    fn entries_are_listed_newest_first_with_undone_marks() {
        let directory = tempfile::tempdir().expect("tempdir");
        let log = ActivityLog::new(directory.path().join("activity"));
        assert!(log.list(10).is_empty());
        log.append(&entry("one", "s1"), &change()).expect("append");
        log.append(&entry("two", "s1"), &change()).expect("append");
        log.append(&entry("three", "s2"), &change())
            .expect("append");
        log.mark_undone("two").expect("mark");

        let listed = log.list(10);
        let ids: Vec<&str> = listed.iter().map(|entry| entry.id.as_str()).collect();
        assert_eq!(ids, vec!["three", "two", "one"]);
        assert!(listed[1].undone);
        assert!(!listed[0].undone);
        assert_eq!(log.list(1).len(), 1);
        assert_eq!(log.session_newest_first("s1").len(), 2);
        assert_eq!(log.changes("one").expect("changes"), change());
        assert_eq!(
            log.find("nope").map(|_| ()).map_err(|error| error.code()),
            Err("not_found")
        );
    }

    #[test]
    fn broken_lines_are_skipped() {
        let directory = tempfile::tempdir().expect("tempdir");
        let log = ActivityLog::new(directory.path());
        log.append(&entry("one", "s"), &change()).expect("append");
        let mut file = OpenOptions::new()
            .append(true)
            .open(directory.path().join(LOG_FILE_NAME))
            .expect("open");
        file.write_all(b"not json\n").expect("write");
        log.append(&entry("two", "s"), &change()).expect("append");
        assert_eq!(log.list(10).len(), 2);
    }

    #[test]
    fn old_entries_are_pruned_with_their_saved_state() {
        let directory = tempfile::tempdir().expect("tempdir");
        let log = ActivityLog::new(directory.path());
        for number in 0..=MOST_ENTRIES_KEPT {
            log.append(&entry(&format!("e{number}"), "s"), &change())
                .expect("append");
        }
        let listed = log.list(usize::MAX);
        assert_eq!(listed.len(), ENTRIES_KEPT_AFTER_PRUNING);
        assert_eq!(listed[0].id, format!("e{MOST_ENTRIES_KEPT}"));
        assert!(log.changes("e0").is_err());
        assert!(log.changes(&format!("e{MOST_ENTRIES_KEPT}")).is_ok());
    }
}
