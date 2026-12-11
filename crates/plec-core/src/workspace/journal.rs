use std::fs;
use std::path::Path;

use crate::activity::{
    ActivityAction, ActivityEntry, ActivityLog, FileChange, FileState, SubjectKind,
};
use crate::clock::now_timestamp;
use crate::error::{PlecError, PlecResult};
use crate::model::{BuiltinKind, ObjectType};
use crate::vault::{LEGACY_FOLDER, PLEC_FOLDER, VaultFileKind, relative_to, stem_of, write_atomic};

use super::Actor;
use super::sync::{Inner, Touched};
use super::views::VaultChange;

const ACTIVITY_FOLDER: &str = "activity";

fn is_internal(relative: &str) -> bool {
    matches!(
        relative.split('/').next(),
        Some(PLEC_FOLDER | LEGACY_FOLDER)
    )
}

pub(super) fn is_activity_log(relative: &str) -> bool {
    relative
        == format!(
            "{PLEC_FOLDER}/{ACTIVITY_FOLDER}/{}",
            crate::activity::LOG_FILE_NAME
        )
}

fn current_path(relative: &str) -> String {
    match relative.split_once('/') {
        Some((LEGACY_FOLDER, rest)) => format!("{PLEC_FOLDER}/{rest}"),
        _ => relative.to_owned(),
    }
}

fn subject_kind_of(object_type: &ObjectType) -> (SubjectKind, Option<ObjectType>) {
    match object_type.builtin() {
        Some(BuiltinKind::Paper) => (SubjectKind::Paper, None),
        Some(BuiltinKind::Concept) => (SubjectKind::Concept, None),
        Some(BuiltinKind::Idea) => (SubjectKind::Idea, None),
        Some(BuiltinKind::Direction) => (SubjectKind::Direction, None),
        None => (SubjectKind::Object, Some(object_type.clone())),
    }
}

impl Inner {
    pub fn activity_log(&self) -> ActivityLog {
        ActivityLog::new(self.paths.plec_folder().join(ACTIVITY_FOLDER))
    }

    pub fn note(&mut self, absolute: &Path) {
        let Some(relative) = relative_to(self.paths.root(), absolute) else {
            return;
        };
        let Some(touched) = self.touched.as_mut() else {
            return;
        };
        if touched.iter().any(|item| item.path == relative) {
            return;
        }
        touched.push(Touched {
            path: relative,
            before: FileState::read(absolute),
        });
    }

    pub fn record_activity(
        &mut self,
        action: ActivityAction,
        actor: &Actor,
        touched: Vec<Touched>,
    ) -> PlecResult<()> {
        let mut files: Vec<FileChange> = Vec::with_capacity(touched.len());
        for item in touched {
            let (Some(before), Some(after)) = (
                item.before.into_text(),
                FileState::read(&self.paths.absolute(&item.path)).into_text(),
            ) else {
                return Ok(());
            };
            if before != after {
                files.push(FileChange {
                    path: item.path,
                    before,
                    after,
                });
            }
        }
        let content: Vec<&FileChange> = files
            .iter()
            .filter(|file| !is_internal(&file.path))
            .collect();
        let Some(primary) = content
            .iter()
            .find(|file| file.after.is_some())
            .or_else(|| content.first())
        else {
            return Ok(());
        };
        let Some(kind) = self.classify(&primary.path) else {
            return Ok(());
        };
        let located = match (&kind, primary.after.is_some()) {
            (VaultFileKind::Object(_), true) => self.index.locate_at(&primary.path)?,
            _ => None,
        };
        let (subject_kind, subject_type) = match &kind {
            VaultFileKind::Object(object_type) => subject_kind_of(object_type),
            VaultFileKind::Board => (SubjectKind::Board, None),
        };
        let entry = ActivityEntry {
            id: uuid::Uuid::new_v4().to_string(),
            time: now_timestamp(),
            actor: actor.name.clone(),
            session: actor.session.clone(),
            action,
            subject: located.as_ref().map_or_else(
                || stem_of(&primary.path).to_owned(),
                |found| found.title.clone(),
            ),
            subject_kind,
            subject_type,
            object_id: located.map(|found| found.id),
            path: primary.path.clone(),
            file_count: u32::try_from(files.len()).unwrap_or(u32::MAX),
            undone: false,
        };
        self.activity_log().append(&entry, &files)
    }

    pub fn undo_activity(
        &mut self,
        id: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<ActivityEntry> {
        let log = self.activity_log();
        let mut entry = log.find(id)?;
        if entry.undone {
            return Err(PlecError::invalid("this change was already undone"));
        }
        let files: Vec<FileChange> = log
            .changes(id)?
            .into_iter()
            .map(|file| FileChange {
                path: current_path(&file.path),
                ..file
            })
            .collect();
        for file in &files {
            let current = FileState::read(&self.paths.absolute(&file.path));
            if current != FileState::of(&file.after) {
                return Err(PlecError::invalid(format!(
                    "'{}' was changed after this, undo the later changes first",
                    file.path
                )));
            }
        }
        for file in files.iter().rev() {
            let absolute = self.paths.absolute(&file.path);
            match &file.before {
                Some(text) => write_atomic(&absolute, text.as_bytes())?,
                None => fs::remove_file(&absolute)?,
            }
        }
        let content: Vec<String> = files
            .iter()
            .filter(|file| !is_internal(&file.path))
            .map(|file| file.path.clone())
            .collect();
        if content.len() != files.len() {
            changes.push(VaultChange::TrashChanged);
        }
        self.reconcile(Some(content), changes)?;
        log.mark_undone(id)?;
        entry.undone = true;
        Ok(entry)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_recorded_before_the_rename_point_into_the_current_folder() {
        assert_eq!(
            current_path(".plura/trash/Ideas/Old.md"),
            ".plec/trash/Ideas/Old.md"
        );
        assert_eq!(
            current_path(".plec/trash/Ideas/New.md"),
            ".plec/trash/Ideas/New.md"
        );
        assert_eq!(current_path("Ideas/Note.md"), "Ideas/Note.md");
        assert_eq!(current_path(".plura"), ".plura");
        assert_eq!(current_path("Ideas/.plura/x.md"), "Ideas/.plura/x.md");
        assert!(is_internal(".plura/trash/Ideas/Old.md"));
        assert!(is_internal(".plec/trash/Ideas/New.md"));
        assert!(!is_internal("Ideas/Note.md"));
    }

    #[test]
    fn only_the_journal_itself_counts_as_the_activity_log() {
        assert!(is_activity_log(".plec/activity/log.jsonl"));
        assert!(!is_activity_log(".plec/activity/changes/one.json"));
        assert!(!is_activity_log(".plura/activity/log.jsonl"));
        assert!(!is_activity_log("Ideas/log.jsonl"));
    }
}
