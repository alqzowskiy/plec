use std::fs;
use std::path::Path;

use crate::activity::{
    ActivityAction, ActivityEntry, ActivityLog, FileChange, FileState, SubjectKind,
};
use crate::clock::now_timestamp;
use crate::error::{PluraError, PluraResult};
use crate::model::ObjectType;
use crate::vault::{PLURA_FOLDER, VaultFileKind, classify, relative_to, stem_of, write_atomic};

use super::Actor;
use super::sync::{Inner, Touched};
use super::views::VaultChange;

const ACTIVITY_FOLDER: &str = "activity";

fn is_internal(relative: &str) -> bool {
    relative.split('/').next() == Some(PLURA_FOLDER)
}

fn subject_kind_of(object_type: ObjectType) -> SubjectKind {
    match object_type {
        ObjectType::Paper => SubjectKind::Paper,
        ObjectType::Concept => SubjectKind::Concept,
        ObjectType::Idea => SubjectKind::Idea,
        ObjectType::Direction => SubjectKind::Direction,
    }
}

impl Inner {
    pub fn activity_log(&self) -> ActivityLog {
        ActivityLog::new(self.paths.plura_folder().join(ACTIVITY_FOLDER))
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
    ) -> PluraResult<()> {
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
        let Some(kind) = classify(&primary.path) else {
            return Ok(());
        };
        let located = match (kind, primary.after.is_some()) {
            (VaultFileKind::Object(_), true) => self.index.locate_at(&primary.path)?,
            _ => None,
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
            subject_kind: match kind {
                VaultFileKind::Object(object_type) => subject_kind_of(object_type),
                VaultFileKind::Board => SubjectKind::Board,
            },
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
    ) -> PluraResult<ActivityEntry> {
        let log = self.activity_log();
        let mut entry = log.find(id)?;
        if entry.undone {
            return Err(PluraError::invalid("this change was already undone"));
        }
        let files = log.changes(id)?;
        for file in &files {
            let current = FileState::read(&self.paths.absolute(&file.path));
            if current != FileState::of(&file.after) {
                return Err(PluraError::invalid(format!(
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
