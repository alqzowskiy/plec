use std::fs;
use std::path::PathBuf;

use crate::error::{PlecError, PlecResult};
use crate::frontmatter::parse_object_in;
use crate::vault::{
    VaultFileKind, extension_of, folder_of, relative_to, stem_of, unique_relative_path,
    visible_files_under,
};

use super::sync::Inner;
use super::views::{TrashEntry, VaultChange};

const KIND_OBJECT: &str = "object";
const KIND_BOARD: &str = "board";

impl Inner {
    fn trash_absolute(&self, trash_path: &str) -> PlecResult<PathBuf> {
        let segments: Vec<&str> = trash_path.split('/').collect();
        let is_safe = !segments.is_empty()
            && segments
                .iter()
                .all(|segment| !segment.is_empty() && *segment != "." && *segment != "..");
        if !is_safe {
            return Err(PlecError::invalid(format!(
                "'{trash_path}' is not a valid trash path"
            )));
        }
        Ok(segments
            .iter()
            .fold(self.paths.trash_folder(), |path, segment| {
                path.join(segment)
            }))
    }

    fn describe_trash_entry(&self, trash_path: &str) -> Option<TrashEntry> {
        let kind = self.classify(trash_path)?;
        let stem = stem_of(trash_path).to_owned();
        let VaultFileKind::Object(folder_type) = kind else {
            return Some(TrashEntry {
                trash_path: trash_path.to_owned(),
                kind: KIND_BOARD.to_owned(),
                title: stem,
                id: None,
                object_type: None,
            });
        };
        let absolute = self.trash_absolute(trash_path).ok()?;
        let parsed = fs::read_to_string(absolute).ok().and_then(|text| {
            parse_object_in(self.description(), &text, folder_type.clone(), &stem).ok()
        });
        Some(match parsed {
            Some(parsed) => TrashEntry {
                trash_path: trash_path.to_owned(),
                kind: KIND_OBJECT.to_owned(),
                title: parsed.document.title,
                id: parsed.has_id.then_some(parsed.document.id),
                object_type: Some(parsed.document.object_type),
            },
            None => TrashEntry {
                trash_path: trash_path.to_owned(),
                kind: KIND_OBJECT.to_owned(),
                title: stem,
                id: None,
                object_type: Some(folder_type),
            },
        })
    }

    pub fn list_trash(&self) -> PlecResult<Vec<TrashEntry>> {
        let trash_folder = self.paths.trash_folder();
        let mut entries: Vec<TrashEntry> = visible_files_under(&trash_folder)?
            .iter()
            .filter_map(|absolute| relative_to(&trash_folder, absolute))
            .filter_map(|trash_path| self.describe_trash_entry(&trash_path))
            .collect();
        entries.sort_by_key(|entry| entry.title.to_lowercase());
        Ok(entries)
    }

    pub fn trash_file(
        &mut self,
        relative: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<TrashEntry> {
        let source = self.paths.absolute(relative);
        if !source.exists() {
            return Err(PlecError::not_found(format!("file '{relative}'")));
        }
        let trash_folder = self.paths.trash_folder();
        let trash_path = unique_relative_path(
            folder_of(relative),
            stem_of(relative),
            extension_of(relative),
            |candidate| {
                self.trash_absolute(candidate)
                    .map_or(true, |absolute| absolute.exists())
            },
        );
        let target = self.trash_absolute(&trash_path)?;
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::create_dir_all(&trash_folder)?;
        self.note(&source);
        self.note(&target);
        fs::rename(&source, &target)?;
        self.forget_file(relative, changes)?;
        changes.push(VaultChange::TrashChanged);
        self.describe_trash_entry(&trash_path)
            .ok_or_else(|| PlecError::invalid(format!("'{relative}' cannot be trashed")))
    }

    pub fn trash_object(
        &mut self,
        id: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<TrashEntry> {
        self.ensure_persisted(id, changes)?;
        let loaded = self.load_object(id)?;
        self.trash_file(&loaded.path, changes)
    }

    pub fn restore_trash_entry(
        &mut self,
        trash_path: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<String> {
        let source = self.trash_absolute(trash_path)?;
        if !source.is_file() {
            return Err(PlecError::not_found(format!("trash entry '{trash_path}'")));
        }
        if self.classify(trash_path).is_none() {
            return Err(PlecError::invalid(format!(
                "'{trash_path}' is not an object or a board"
            )));
        }
        let restored = unique_relative_path(
            folder_of(trash_path),
            stem_of(trash_path),
            extension_of(trash_path),
            |candidate| self.is_taken(candidate),
        );
        let target = self.paths.absolute(&restored);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        self.note(&source);
        self.note(&target);
        fs::rename(&source, &target)?;
        self.refresh_file(&restored, changes)?;
        changes.push(VaultChange::TrashChanged);
        Ok(restored)
    }

    pub fn restore_object(
        &mut self,
        id: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<String> {
        let entry = self
            .list_trash()?
            .into_iter()
            .find(|entry| entry.id.as_deref() == Some(id))
            .ok_or_else(|| PlecError::not_found(format!("object '{id}' in trash")))?;
        let restored = self.restore_trash_entry(&entry.trash_path, changes)?;
        self.index
            .locate_at(&restored)?
            .map(|located| located.id)
            .ok_or_else(|| PlecError::not_found(format!("object '{id}'")))
    }

    pub fn delete_trash_entry(
        &mut self,
        trash_path: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let target = self.trash_absolute(trash_path)?;
        if !target.is_file() {
            return Err(PlecError::not_found(format!("trash entry '{trash_path}'")));
        }
        fs::remove_file(target)?;
        changes.push(VaultChange::TrashChanged);
        Ok(())
    }

    pub fn empty_trash(&mut self, changes: &mut Vec<VaultChange>) -> PlecResult<usize> {
        let files = visible_files_under(&self.paths.trash_folder())?;
        for file in &files {
            fs::remove_file(file)?;
        }
        if !files.is_empty() {
            changes.push(VaultChange::TrashChanged);
        }
        Ok(files.len())
    }
}
