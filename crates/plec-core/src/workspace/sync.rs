use std::collections::{HashMap, HashSet};
use std::fs;
use std::io;

use sha2::{Digest, Sha256};

use crate::activity::FileState;
use crate::board::{NODE_FILE, parse_canvas};
use crate::clock::timestamp_from_unix_nanoseconds;
use crate::error::{PlecError, PlecResult};
use crate::frontmatter::{parse_object_in, render_object_in};
use crate::index::{BoardItemRecord, Index};
use crate::model::{ObjectDocument, ObjectType};
use crate::space::{SpaceDescription, SpaceState};
use crate::vault::{
    FileStamp, VaultFileKind, VaultPaths, revision_of, stamp_of, stem_of, write_atomic,
};

use super::views::VaultChange;

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct KnownEntry {
    pub revision: String,
    pub object_id: Option<String>,
    pub stamp: FileStamp,
}

pub(crate) struct LoadedObject {
    pub path: String,
    pub document: ObjectDocument,
    pub revision: String,
    pub persisted: bool,
}

pub(crate) struct Touched {
    pub path: String,
    pub before: FileState,
}

pub(crate) struct Inner {
    pub paths: VaultPaths,
    pub index: Index,
    pub known: HashMap<String, KnownEntry>,
    pub touched: Option<Vec<Touched>>,
    pub space: SpaceState,
}

pub(crate) fn path_based_id(relative: &str) -> String {
    let digest = Sha256::digest(relative.to_lowercase().as_bytes());
    let mut seed = [0u8; 16];
    seed.copy_from_slice(&digest[..16]);
    uuid::Builder::from_random_bytes(seed)
        .into_uuid()
        .to_string()
}

fn same_path(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

impl Inner {
    pub fn description(&self) -> &SpaceDescription {
        &self.space.description
    }

    pub fn classify(&self, relative: &str) -> Option<VaultFileKind> {
        self.space.description.classify(relative)
    }

    pub fn load_known(&mut self) -> PlecResult<()> {
        self.known = self
            .index
            .known_files()?
            .into_iter()
            .map(|file| {
                (
                    file.path,
                    KnownEntry {
                        revision: file.revision,
                        object_id: file.object_id,
                        stamp: file.stamp,
                    },
                )
            })
            .collect();
        Ok(())
    }

    pub fn is_taken(&self, relative: &str) -> bool {
        self.index.is_path_taken(relative).unwrap_or(false)
            || self.paths.absolute(relative).exists()
    }

    pub fn reconcile(
        &mut self,
        scope: Option<Vec<String>>,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let candidates = match scope {
            Some(paths) => paths
                .into_iter()
                .map(|path| {
                    let stamp = stamp_of(&self.paths.absolute(&path)).ok();
                    (path, stamp)
                })
                .collect(),
            None => self.every_candidate()?,
        };
        self.index.begin()?;
        match self.apply_candidates(candidates, changes) {
            Ok(()) => self.index.commit(),
            Err(error) => {
                let _ = self.index.rollback();
                let _ = self.load_known();
                Err(error)
            }
        }
    }

    fn every_candidate(&self) -> PlecResult<Vec<(String, Option<FileStamp>)>> {
        let scanned = self.paths.scan(&self.space.description)?;
        let present: HashSet<&str> = scanned.iter().map(|(path, _)| path.as_str()).collect();
        let vanished: Vec<(String, Option<FileStamp>)> = self
            .known
            .keys()
            .filter(|path| !present.contains(path.as_str()))
            .map(|path| (path.clone(), None))
            .collect();
        Ok(scanned
            .into_iter()
            .map(|(path, stamp)| (path, Some(stamp)))
            .chain(vanished)
            .collect())
    }

    fn apply_candidates(
        &mut self,
        candidates: Vec<(String, Option<FileStamp>)>,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let (present, vanished): (Vec<_>, Vec<_>) = candidates
            .into_iter()
            .partition(|(_, stamp)| stamp.is_some());
        for (path, stamp) in present {
            let unchanged = self
                .known
                .get(&path)
                .is_some_and(|known| Some(known.stamp) == stamp);
            if !unchanged {
                self.refresh_file(&path, changes)?;
            }
        }
        for (path, _) in vanished {
            self.forget_file(&path, changes)?;
        }
        Ok(())
    }

    pub fn refresh_file(
        &mut self,
        relative: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let Some(kind) = self.classify(relative) else {
            return Ok(());
        };
        let absolute = self.paths.absolute(relative);
        let bytes = match fs::read(&absolute) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return self.forget_file(relative, changes);
            }
            Err(error) => return Err(error.into()),
        };
        let revision = revision_of(&bytes);
        let stamp = stamp_of(&absolute).unwrap_or_default();
        if let Some(known) = self.known.get_mut(relative)
            && known.revision == revision
        {
            known.stamp = stamp;
            return self.index.update_stamp(relative, stamp);
        }
        match kind {
            VaultFileKind::Object(object_type) => {
                self.index_object(relative, object_type, &bytes, revision, stamp, changes)
            }
            VaultFileKind::Board => self.index_board(relative, &bytes, revision, stamp, changes),
        }
    }

    fn index_object(
        &mut self,
        relative: &str,
        fallback_type: ObjectType,
        bytes: &[u8],
        revision: String,
        stamp: FileStamp,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let Ok((mut document, _)) = self.document_from_bytes(relative, fallback_type, bytes, stamp)
        else {
            return self.remember_unreadable(relative, revision, stamp, changes);
        };
        if let Some(existing) = self.index.locate(&document.id)?
            && !same_path(&existing.path, relative)
            && self.paths.absolute(&existing.path).exists()
        {
            document.id = path_based_id(relative);
        }
        let definitions = self.space.description.fields_of(&document.object_type);
        self.index
            .upsert_object(relative, &revision, stamp, &document, definitions)?;
        self.known.insert(
            relative.to_owned(),
            KnownEntry {
                revision,
                object_id: Some(document.id.clone()),
                stamp,
            },
        );
        changes.push(VaultChange::ObjectChanged { id: document.id });
        Ok(())
    }

    fn document_from_bytes(
        &self,
        relative: &str,
        fallback_type: ObjectType,
        bytes: &[u8],
        stamp: FileStamp,
    ) -> PlecResult<(ObjectDocument, bool)> {
        let text = std::str::from_utf8(bytes)
            .map_err(|_| PlecError::Parse(format!("'{relative}' is not UTF-8 text")))?;
        let parsed = parse_object_in(
            &self.space.description,
            text,
            fallback_type,
            stem_of(relative),
        )?;
        let mut document = parsed.document;
        if !parsed.has_id {
            document.id = path_based_id(relative);
        }
        if !parsed.has_timestamps {
            let modified = timestamp_from_unix_nanoseconds(stamp.modified);
            document.created = modified.clone();
            document.updated = modified;
        }
        Ok((document, parsed.complete))
    }

    fn remember_unreadable(
        &mut self,
        relative: &str,
        revision: String,
        stamp: FileStamp,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        if let Some(id) = self.index.remove_object_at(relative)? {
            changes.push(VaultChange::ObjectRemoved { id });
        }
        self.known.insert(
            relative.to_owned(),
            KnownEntry {
                revision,
                object_id: None,
                stamp,
            },
        );
        Ok(())
    }

    pub fn index_board(
        &mut self,
        relative: &str,
        bytes: &[u8],
        revision: String,
        stamp: FileStamp,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let canvas = std::str::from_utf8(bytes)
            .ok()
            .and_then(|text| parse_canvas(text).ok())
            .unwrap_or_default();
        let items: Vec<BoardItemRecord> = canvas
            .nodes
            .iter()
            .filter(|node| node.node_type == NODE_FILE)
            .map(|node| BoardItemRecord {
                object_id: node.plec_object_id.clone(),
                file_path: node.file.clone(),
            })
            .collect();
        self.index
            .upsert_board(relative, &revision, stamp, &items)?;
        self.known.insert(
            relative.to_owned(),
            KnownEntry {
                revision,
                object_id: None,
                stamp,
            },
        );
        changes.push(VaultChange::BoardChanged {
            path: relative.to_owned(),
        });
        Ok(())
    }

    pub fn forget_file(
        &mut self,
        relative: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<()> {
        let entry = self.known.remove(relative);
        match self.classify(relative) {
            Some(VaultFileKind::Board) => {
                let indexed_here = self
                    .index
                    .board_at(relative)?
                    .is_some_and(|board| board.path == relative);
                if indexed_here {
                    self.index.remove_board_at(relative)?;
                }
                if indexed_here || entry.is_some() {
                    changes.push(VaultChange::BoardRemoved {
                        path: relative.to_owned(),
                    });
                }
            }
            Some(VaultFileKind::Object(_)) => {
                let indexed_here = self
                    .index
                    .locate_at(relative)?
                    .filter(|located| located.path == relative);
                if let Some(located) = indexed_here {
                    self.index.remove_object_at(relative)?;
                    changes.push(VaultChange::ObjectRemoved { id: located.id });
                } else if let Some(id) = entry.and_then(|entry| entry.object_id)
                    && self.index.locate(&id)?.is_none()
                {
                    changes.push(VaultChange::ObjectRemoved { id });
                }
            }
            None => {}
        }
        Ok(())
    }

    pub fn load_object(&self, id: &str) -> PlecResult<LoadedObject> {
        let located = self
            .index
            .locate(id)?
            .ok_or_else(|| PlecError::not_found(format!("object '{id}'")))?;
        let absolute = self.paths.absolute(&located.path);
        let bytes = fs::read(&absolute).map_err(|error| match error.kind() {
            io::ErrorKind::NotFound => PlecError::not_found(format!("object '{id}'")),
            _ => PlecError::from(error),
        })?;
        let stamp = stamp_of(&absolute).unwrap_or_default();
        let (mut document, complete) =
            self.document_from_bytes(&located.path, located.object_type.clone(), &bytes, stamp)?;
        let persisted = complete && document.id == id;
        document.id = id.to_owned();
        Ok(LoadedObject {
            path: located.path,
            document,
            revision: revision_of(&bytes),
            persisted,
        })
    }

    pub fn store_object(
        &mut self,
        relative: &str,
        document: &ObjectDocument,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<String> {
        let mut document = document.clone();
        self.space
            .description
            .conform_fields(&document.object_type, &mut document.fields);
        let document = &document;
        let text = render_object_in(&self.space.description, document)?;
        let absolute = self.paths.absolute(relative);
        self.note(&absolute);
        write_atomic(&absolute, text.as_bytes())?;
        let revision = revision_of(text.as_bytes());
        let stamp = stamp_of(&absolute).unwrap_or_default();
        let definitions = self.space.description.fields_of(&document.object_type);
        self.index
            .upsert_object(relative, &revision, stamp, document, definitions)?;
        self.known.insert(
            relative.to_owned(),
            KnownEntry {
                revision: revision.clone(),
                object_id: Some(document.id.clone()),
                stamp,
            },
        );
        changes.push(VaultChange::ObjectChanged {
            id: document.id.clone(),
        });
        Ok(revision)
    }

    pub fn ensure_persisted(&mut self, id: &str, changes: &mut Vec<VaultChange>) -> PlecResult<()> {
        let loaded = self.load_object(id)?;
        if !loaded.persisted {
            self.store_object(&loaded.path, &loaded.document, changes)?;
        }
        Ok(())
    }
}
