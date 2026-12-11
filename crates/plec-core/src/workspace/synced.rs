use std::fs;

use crate::activity::ActivityAction;
use crate::board::{Canvas, render_canvas};
use crate::error::{PlecError, PlecResult};
use crate::frontmatter::{parse_object_in, render_object_in};
use crate::model::{ObjectDocument, ObjectType};
use crate::vault::{VaultFileKind, extension_of, folder_of, stem_of, unique_relative_path};

use super::Workspace;
use super::sync::Inner;
use super::views::VaultChange;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncActor {
    pub name: String,
    pub session: String,
}

fn same_path(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

fn found<T>(result: PlecResult<T>) -> PlecResult<Option<T>> {
    match result {
        Ok(value) => Ok(Some(value)),
        Err(PlecError::NotFound(_)) => Ok(None),
        Err(error) => Err(error),
    }
}

fn require_object_path(kind: Option<VaultFileKind>, relative: &str) -> PlecResult<()> {
    match kind {
        Some(VaultFileKind::Object(_)) => Ok(()),
        _ => Err(PlecError::invalid(format!(
            "'{relative}' is not an object path"
        ))),
    }
}

fn require_board_path(kind: Option<VaultFileKind>, relative: &str) -> PlecResult<()> {
    match kind {
        Some(VaultFileKind::Board) => Ok(()),
        _ => Err(PlecError::invalid(format!(
            "'{relative}' is not a board path"
        ))),
    }
}

impl Inner {
    fn file_object_id(&self, relative: &str) -> Option<String> {
        if let Ok(Some(located)) = self.index.locate_at(relative) {
            return Some(located.id);
        }
        let text = fs::read_to_string(self.paths.absolute(relative)).ok()?;
        let fallback = match self.classify(relative) {
            Some(VaultFileKind::Object(object_type)) => object_type,
            _ => ObjectType::IDEA,
        };
        let parsed =
            parse_object_in(self.description(), &text, fallback, stem_of(relative)).ok()?;
        parsed.has_id.then_some(parsed.document.id)
    }

    fn taken_by_other(&self, relative: &str, id: &str) -> bool {
        self.is_taken(relative) && self.file_object_id(relative).as_deref() != Some(id)
    }

    fn place_synced_object(
        &mut self,
        relative: &str,
        id: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<(String, bool)> {
        let target = if self.taken_by_other(relative, id) {
            unique_relative_path(
                folder_of(relative),
                stem_of(relative),
                extension_of(relative),
                |candidate| self.taken_by_other(candidate, id),
            )
        } else {
            relative.to_owned()
        };
        let current = self
            .index
            .locate(id)?
            .map(|located| located.path)
            .filter(|path| self.paths.absolute(path).exists());
        let Some(current) = current.filter(|path| *path != target) else {
            return Ok((target, false));
        };
        let source = self.paths.absolute(&current);
        let destination = self.paths.absolute(&target);
        self.note(&source);
        self.note(&destination);
        if let Some(parent) = destination.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::rename(&source, &destination)?;
        self.forget_file(&current, changes)?;
        Ok((target, true))
    }

    fn move_file(
        &mut self,
        from: &str,
        to: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<String> {
        let source = self.paths.absolute(from);
        if !source.exists() {
            return Err(PlecError::not_found(format!("file '{from}'")));
        }
        if from == to {
            return Ok(to.to_owned());
        }
        let target = if !same_path(from, to) && self.is_taken(to) {
            unique_relative_path(folder_of(to), stem_of(to), extension_of(to), |candidate| {
                !same_path(candidate, from) && self.is_taken(candidate)
            })
        } else {
            to.to_owned()
        };
        let destination = self.paths.absolute(&target);
        self.note(&source);
        self.note(&destination);
        if let Some(parent) = destination.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::rename(&source, &destination)?;
        self.forget_file(from, changes)?;
        self.refresh_file(&target, changes)?;
        Ok(target)
    }
}

impl Workspace {
    pub fn object_document(&self, id: &str) -> PlecResult<Option<(String, ObjectDocument)>> {
        self.read(|inner| {
            found(
                inner
                    .load_object(id.trim())
                    .map(|loaded| (loaded.path, loaded.document)),
            )
        })
    }

    pub fn board_canvas(&self, relative_path: &str) -> PlecResult<Option<Canvas>> {
        self.read(|inner| found(inner.load_board(relative_path).map(|(canvas, _)| canvas)))
    }

    pub fn write_synced_object(
        &self,
        relative_path: &str,
        document: &ObjectDocument,
        actor: &SyncActor,
    ) -> PlecResult<String> {
        require_object_path(self.classify_path(relative_path), relative_path)?;
        let text = {
            let space = self.space_description();
            let mut conformed = document.clone();
            space.conform_fields(&conformed.object_type, &mut conformed.fields);
            render_object_in(&space, &conformed)?
        };
        let exists = self.read(|inner| Ok(inner.index.locate(&document.id)?.is_some()))?;
        let action = if exists {
            ActivityAction::Updated
        } else {
            ActivityAction::Created
        };
        self.mutate_by(action, actor, |inner, changes| {
            let (path, moved) = inner.place_synced_object(relative_path, &document.id, changes)?;
            let current = fs::read(inner.paths.absolute(&path)).ok();
            if current.as_deref() != Some(text.as_bytes()) {
                inner.store_object(&path, document, changes)?;
            } else if moved {
                inner.refresh_file(&path, changes)?;
            }
            Ok(path)
        })
    }

    pub fn write_synced_board(
        &self,
        relative_path: &str,
        canvas: &Canvas,
        actor: &SyncActor,
    ) -> PlecResult<String> {
        require_board_path(self.classify_path(relative_path), relative_path)?;
        let text = render_canvas(canvas)?;
        let existing = fs::read(self.absolute_path(relative_path)).ok();
        if existing.as_deref() == Some(text.as_bytes()) {
            return Ok(relative_path.to_owned());
        }
        let action = if existing.is_some() {
            ActivityAction::BoardChanged
        } else {
            ActivityAction::BoardCreated
        };
        self.mutate_by(action, actor, |inner, changes| {
            inner.store_board(relative_path, canvas, changes)?;
            Ok(relative_path.to_owned())
        })
    }

    pub fn move_synced_file(&self, from: &str, to: &str, actor: &SyncActor) -> PlecResult<String> {
        let action = match (self.classify_path(from), self.classify_path(to)) {
            (Some(VaultFileKind::Board), Some(VaultFileKind::Board)) => {
                ActivityAction::BoardRenamed
            }
            (Some(VaultFileKind::Object(_)), Some(VaultFileKind::Object(_))) => {
                ActivityAction::Updated
            }
            _ => {
                return Err(PlecError::invalid(format!(
                    "cannot move '{from}' to '{to}'"
                )));
            }
        };
        self.mutate_by(action, actor, |inner, changes| {
            inner.move_file(from, to, changes)
        })
    }

    pub fn set_synced_trashed(
        &self,
        object_id: &str,
        trashed: bool,
        actor: &SyncActor,
    ) -> PlecResult<()> {
        let id = object_id.trim();
        let present = self.read(|inner| Ok(inner.index.locate(id)?.is_some()))?;
        if trashed {
            if !present {
                return Ok(());
            }
            return self.mutate_by(ActivityAction::Trashed, actor, |inner, changes| {
                inner.trash_object(id, changes).map(|_| ())
            });
        }
        if present {
            return Ok(());
        }
        let in_trash = self.read(|inner| {
            Ok(inner
                .list_trash()?
                .iter()
                .any(|entry| entry.id.as_deref() == Some(id)))
        })?;
        if !in_trash {
            return Ok(());
        }
        self.mutate_by(ActivityAction::Restored, actor, |inner, changes| {
            inner.restore_object(id, changes).map(|_| ())
        })
    }

    pub fn trash_synced_board(&self, relative_path: &str, actor: &SyncActor) -> PlecResult<()> {
        require_board_path(self.classify_path(relative_path), relative_path)?;
        if !self.absolute_path(relative_path).exists() {
            return Ok(());
        }
        self.mutate_by(ActivityAction::BoardTrashed, actor, |inner, changes| {
            inner.trash_file(relative_path, changes).map(|_| ())
        })
    }
}
