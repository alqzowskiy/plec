use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use plec_core::board::{Canvas, render_canvas};
use plec_core::frontmatter::{parse_object_in, render_object_in};
use plec_core::vault::{
    ATTACHMENTS_FOLDER, FileStamp, VaultFileKind, extension_of, folder_of, relative_to,
    revision_of, stamp_of, stem_of, unique_relative_path, visible_files_under,
};
use plec_core::{ListQuery, ObjectDocument, SyncActor, VaultChange, Workspace};
use yrs::updates::decoder::Decode;
use yrs::updates::encoder::Encode;
use yrs::{Doc, OffsetKind, Options, ReadTxn, StateVector, Transact, TransactionMut, Update};

use crate::SyncError;
use crate::doc::{
    AttachmentEntry, DocKind, SPACE_DOC, SpaceEntry, attachments, board_doc_id, board_entries,
    board_entry, board_id_for_path, canonical_doc_id, is_valid_doc_id, new_doc, object_doc_id,
    object_entries, object_entry, object_head_id, object_key, parse_doc_id, read_board,
    read_object_in, set_attachment, set_board_entry, set_object_entry, set_space_file,
    set_space_name, space_file, space_name, write_board, write_object,
};
use crate::store::SyncStore;

const LARGEST_ATTACHMENT_BYTES: u64 = 200 * 1024 * 1024;
const LARGEST_MERGED_UPDATE_BYTES: usize = 200 * 1024;
const LOCAL_ACTOR_NAME: &str = "Plec";
const LOCAL_ACTOR_SESSION: &str = "sync:local";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LocalUpdate {
    pub doc_id: String,
    pub update: Vec<u8>,
}

struct Plan {
    actor: SyncActor,
    kind: PlanKind,
}

enum PlanKind {
    Space {
        objects: HashMap<String, SpaceEntry>,
        boards: HashMap<String, SpaceEntry>,
        file: Option<String>,
    },
    Object {
        base: Vec<u8>,
        rendered: Option<String>,
    },
    Board {
        id: String,
        base: Vec<u8>,
        rendered: Option<String>,
    },
}

pub struct Bridge {
    workspace: Arc<Workspace>,
    store: SyncStore,
    docs: HashMap<String, Doc>,
    echo: HashMap<String, String>,
    dirty: HashSet<String>,
    stale: HashMap<String, Vec<u8>>,
    plans: Vec<(String, Plan)>,
    unwritten: BTreeMap<String, String>,
    unwritten_changed: bool,
    failed_renders: HashMap<String, SyncActor>,
    lost: bool,
    local_actor: SyncActor,
    attachment_hashes: BTreeMap<String, String>,
    hash_cache: Mutex<HashMap<String, (FileStamp, String)>>,
    problems: Vec<String>,
    changed_objects: Vec<String>,
}

fn same_path(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

fn document_error(error: impl std::fmt::Display) -> SyncError {
    SyncError::Document(error.to_string())
}

fn apply_bytes(doc: &Doc, update: &[u8]) -> Result<(), SyncError> {
    let update = Update::decode_v1(update).map_err(document_error)?;
    doc.transact_mut()
        .apply_update(update)
        .map_err(document_error)
}

fn full_state(doc: &Doc) -> Vec<u8> {
    doc.transact()
        .encode_state_as_update_v1(&StateVector::default())
}

fn rendered_board(doc: &Doc) -> Option<String> {
    read_board(doc).and_then(|canvas| render_canvas(&canvas).ok())
}

fn is_safe_attachment_path(relative: &str) -> bool {
    let mut segments = relative.split('/');
    segments.next() == Some(ATTACHMENTS_FOLDER)
        && relative.split('/').count() > 1
        && segments.all(|segment| !segment.is_empty() && !segment.starts_with('.'))
        && !relative.contains('\\')
}

fn coalesce(updates: Vec<LocalUpdate>) -> Vec<LocalUpdate> {
    let mut order: Vec<String> = Vec::new();
    let mut grouped: HashMap<String, Vec<Vec<u8>>> = HashMap::new();
    for update in updates {
        if !grouped.contains_key(&update.doc_id) {
            order.push(update.doc_id.clone());
        }
        grouped
            .entry(update.doc_id)
            .or_default()
            .push(update.update);
    }
    let mut merged = Vec::new();
    for doc_id in order {
        let mut batch: Vec<Vec<u8>> = Vec::new();
        let mut batch_bytes = 0usize;
        for update in grouped.remove(&doc_id).unwrap_or_default() {
            if !batch.is_empty() && batch_bytes + update.len() > LARGEST_MERGED_UPDATE_BYTES {
                merged.extend(merge_batch(&doc_id, std::mem::take(&mut batch)));
                batch_bytes = 0;
            }
            batch_bytes += update.len();
            batch.push(update);
        }
        merged.extend(merge_batch(&doc_id, batch));
    }
    merged
}

fn merge_batch(doc_id: &str, batch: Vec<Vec<u8>>) -> Vec<LocalUpdate> {
    if batch.len() > 1
        && let Ok(update) = yrs::merge_updates_v1(batch.iter().map(Vec::as_slice))
    {
        return vec![LocalUpdate {
            doc_id: doc_id.to_owned(),
            update,
        }];
    }
    batch
        .into_iter()
        .map(|update| LocalUpdate {
            doc_id: doc_id.to_owned(),
            update,
        })
        .collect()
}

impl Bridge {
    pub fn new(workspace: Arc<Workspace>, store: SyncStore) -> Result<Self, SyncError> {
        let mut docs: HashMap<String, Doc> = HashMap::new();
        let mut dirty = HashSet::new();
        let (stored_ids, mut lost) = match store.indexed_doc_ids() {
            Ok(ids) => (ids, false),
            Err(_) => (Vec::new(), true),
        };
        for stored_id in stored_ids {
            let state = match store.load_doc(&stored_id) {
                Ok(Some(state)) => state,
                _ => {
                    lost = true;
                    continue;
                }
            };
            let doc_id = canonical_doc_id(&stored_id);
            if doc_id != stored_id {
                dirty.insert(doc_id.clone());
            }
            let doc = docs.entry(doc_id).or_insert_with(new_doc);
            if apply_bytes(doc, &state).is_err() {
                lost = true;
            }
        }
        if store.last_seq().unwrap_or(0) > 0 && !docs.contains_key(SPACE_DOC) {
            lost = true;
        }
        let attachment_hashes = store.attachment_hashes().unwrap_or_default();
        let unwritten = store.unwritten().unwrap_or_default();
        Ok(Self {
            workspace,
            store,
            docs,
            echo: HashMap::new(),
            dirty,
            stale: HashMap::new(),
            plans: Vec::new(),
            unwritten,
            unwritten_changed: false,
            failed_renders: HashMap::new(),
            lost,
            local_actor: SyncActor {
                name: LOCAL_ACTOR_NAME.to_owned(),
                session: LOCAL_ACTOR_SESSION.to_owned(),
            },
            attachment_hashes,
            hash_cache: Mutex::new(HashMap::new()),
            problems: Vec::new(),
            changed_objects: Vec::new(),
        })
    }

    pub fn lost_documents(&self) -> bool {
        self.lost
    }

    pub fn workspace(&self) -> &Arc<Workspace> {
        &self.workspace
    }

    fn is_object_path(&self, relative: &str) -> bool {
        matches!(
            self.workspace.classify_path(relative),
            Some(VaultFileKind::Object(_))
        )
    }

    fn is_board_path(&self, relative: &str) -> bool {
        matches!(
            self.workspace.classify_path(relative),
            Some(VaultFileKind::Board)
        )
    }

    fn read_document(&self, doc: &Doc) -> Option<ObjectDocument> {
        read_object_in(&self.workspace.space_description(), doc)
    }

    fn rendered_object(&self, doc: &Doc) -> Option<String> {
        let space = self.workspace.space_description();
        read_object_in(&space, doc).and_then(|object| render_object_in(&space, &object).ok())
    }

    fn space_file_in_doc(&self) -> Option<String> {
        self.docs.get(SPACE_DOC).and_then(space_file)
    }

    fn push_space_file(&mut self) -> Result<Vec<LocalUpdate>, SyncError> {
        let local = self.workspace.space_file_text()?;
        if self.space_file_in_doc() == local {
            return Ok(Vec::new());
        }
        Ok(self
            .local_change(SPACE_DOC, |txn, doc| {
                set_space_file(txn, doc, local.as_deref());
            })
            .into_iter()
            .collect())
    }

    fn seed_space_file(&mut self, actor: &SyncActor) -> Result<Vec<LocalUpdate>, SyncError> {
        let local = self.workspace.space_file_text()?;
        let shared = self.space_file_in_doc();
        match (&local, &shared) {
            (Some(local), shared) if shared.as_ref() != Some(local) => self.push_space_file(),
            (None, Some(shared)) => {
                self.workspace
                    .write_synced_space_file(Some(shared), actor)?;
                Ok(Vec::new())
            }
            _ => Ok(Vec::new()),
        }
    }

    fn render_space_file(
        &mut self,
        before: &Option<String>,
        actor: &SyncActor,
    ) -> Result<(Vec<LocalUpdate>, bool), SyncError> {
        let after = self.space_file_in_doc();
        if after == *before {
            return Ok((Vec::new(), false));
        }
        let local = self.workspace.space_file_text()?;
        if local == after {
            return Ok((Vec::new(), false));
        }
        if local != *before {
            return Ok((self.push_space_file()?, false));
        }
        self.workspace
            .write_synced_space_file(after.as_deref(), actor)?;
        Ok((Vec::new(), true))
    }

    pub fn seed_from_files(&mut self) -> Result<Vec<LocalUpdate>, SyncError> {
        let mut updates = Vec::new();
        let local_actor = self.local_actor.clone();
        match self.seed_space_file(&local_actor) {
            Ok(produced) => updates.extend(produced),
            Err(error) => self.problem(plec_core::space::SPACE_FILE, &error),
        }
        for summary in self.workspace.list_objects(&ListQuery::default())?.items {
            match self.workspace.object_document(&summary.id) {
                Ok(Some((path, document))) => {
                    match self.ingest_object(&summary.id, &path, document, &local_actor) {
                        Ok(produced) => updates.extend(produced),
                        Err(error) => self.problem(&path, &error),
                    }
                }
                Ok(None) => {}
                Err(error) => self.problem(&summary.path, &error.into()),
            }
        }
        updates.extend(self.reconcile_boards()?);
        for board in self.workspace.list_boards()? {
            let Some(id) = self.board_id_at(&board.path) else {
                continue;
            };
            match self.workspace.board_canvas(&board.path) {
                Ok(Some(canvas)) => match self.ingest_board(&id, &canvas, &local_actor) {
                    Ok(produced) => updates.extend(produced),
                    Err(error) => self.problem(&board.path, &error),
                },
                Ok(None) => {}
                Err(error) => self.problem(&board.path, &error.into()),
            }
        }
        let space = self.doc(SPACE_DOC);
        if space_name(&space).is_none() {
            let name = self
                .workspace
                .root()
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
                .unwrap_or_default();
            updates.extend(self.local_change(SPACE_DOC, |txn, doc| {
                set_space_name(txn, doc, &name);
            }));
        }
        Ok(coalesce(updates))
    }

    pub fn on_local_change(&mut self, change: &VaultChange) -> Result<Vec<LocalUpdate>, SyncError> {
        match change {
            VaultChange::ObjectChanged { id } | VaultChange::ObjectRemoved { id } => {
                self.object_changed(id)
            }
            VaultChange::BoardChanged { path } | VaultChange::BoardRemoved { path } => {
                self.board_changed(path)
            }
            VaultChange::TrashChanged | VaultChange::ActivityChanged => Ok(Vec::new()),
            VaultChange::IndexRebuilt => self.seed_from_files(),
            VaultChange::SpaceChanged => self.push_space_file(),
        }
    }

    pub fn apply_remote(
        &mut self,
        doc_id: &str,
        update: &[u8],
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        self.receive_remote(doc_id, update, actor)?;
        self.persist()?;
        let updates = self.render_received();
        let _ = self.flush_unwritten();
        Ok(updates)
    }

    pub fn receive_remote(
        &mut self,
        doc_id: &str,
        update: &[u8],
        actor: &SyncActor,
    ) -> Result<(), SyncError> {
        let kind = parse_doc_id(doc_id)
            .ok_or_else(|| SyncError::Document(format!("unknown document '{doc_id}'")))?;
        let doc_id = canonical_doc_id(doc_id);
        let doc = self.doc(&doc_id);
        match self.plans.iter_mut().find(|(known, _)| *known == doc_id) {
            Some((_, plan)) => plan.actor = actor.clone(),
            None => {
                let kind = match kind {
                    DocKind::Space => PlanKind::Space {
                        objects: object_entries(&doc).into_iter().collect(),
                        boards: board_entries(&doc).into_iter().collect(),
                        file: space_file(&doc),
                    },
                    DocKind::Object(_) => PlanKind::Object {
                        base: full_state(&doc),
                        rendered: self.rendered_object(&doc),
                    },
                    DocKind::Board(id) => PlanKind::Board {
                        id,
                        base: full_state(&doc),
                        rendered: rendered_board(&doc),
                    },
                };
                let plan = Plan {
                    actor: actor.clone(),
                    kind,
                };
                self.plans.push((doc_id.clone(), plan));
            }
        }
        apply_bytes(&doc, update)?;
        self.dirty.insert(doc_id);
        Ok(())
    }

    pub fn full_updates(&self) -> Vec<LocalUpdate> {
        self.known_doc_ids()
            .into_iter()
            .filter_map(|doc_id| {
                let update = full_state(self.docs.get(&doc_id)?);
                (update.as_slice() != Update::EMPTY_V1).then_some(LocalUpdate { doc_id, update })
            })
            .collect()
    }

    pub fn has_plans(&self) -> bool {
        !self.plans.is_empty()
    }

    pub fn persist(&mut self) -> Result<(), SyncError> {
        let mut marks = Vec::new();
        for (doc_id, plan) in &self.plans {
            if self.unwritten.contains_key(doc_id) {
                continue;
            }
            let path = match &plan.kind {
                PlanKind::Space { .. } => None,
                PlanKind::Object { .. } => self.object_path(&self.object_id_for_doc(doc_id)),
                PlanKind::Board { id, .. } => self.board_path(id),
            };
            marks.push((doc_id.clone(), path.map(|path| self.content_hash(&path))));
        }
        for (doc_id, hash) in marks {
            self.unwritten.insert(doc_id, hash.unwrap_or_default());
            self.unwritten_changed = true;
        }
        self.flush_unwritten()?;
        self.save_dirty()
    }

    pub fn save_dirty(&mut self) -> Result<(), SyncError> {
        let mut ids: Vec<String> = self.dirty.iter().cloned().collect();
        ids.sort();
        let mut failure = None;
        for doc_id in ids {
            let Some(doc) = self.docs.get(&doc_id) else {
                self.dirty.remove(&doc_id);
                continue;
            };
            match self.store.save_doc(&doc_id, &full_state(doc)) {
                Ok(()) => {
                    self.dirty.remove(&doc_id);
                }
                Err(error) => failure = Some(error),
            }
        }
        failure.map_or(Ok(()), Err)
    }

    pub fn flush_unwritten(&mut self) -> Result<(), SyncError> {
        if self.unwritten_changed {
            self.store.set_unwritten(&self.unwritten)?;
            self.unwritten_changed = false;
        }
        Ok(())
    }

    pub fn render_received(&mut self) -> Vec<LocalUpdate> {
        let plans = std::mem::take(&mut self.plans);
        let planned: HashSet<String> = plans
            .iter()
            .filter(|(_, plan)| matches!(plan.kind, PlanKind::Object { .. }))
            .map(|(doc_id, _)| self.object_id_for_doc(doc_id))
            .collect();
        let (spaces, others): (Vec<_>, Vec<_>) = plans
            .into_iter()
            .partition(|(_, plan)| matches!(plan.kind, PlanKind::Space { .. }));
        let mut updates = Vec::new();
        for (doc_id, plan) in spaces.into_iter().chain(others) {
            let actor = plan.actor;
            let result = match plan.kind {
                PlanKind::Space {
                    objects,
                    boards,
                    file,
                } => self.render_space(&objects, &boards, &file, &actor, &planned),
                PlanKind::Object { base, rendered } => {
                    self.render_object_plan(&doc_id, base, rendered, &actor)
                }
                PlanKind::Board { id, base, rendered } => {
                    self.render_board_plan(&doc_id, &id, base, rendered, &actor)
                }
            };
            match result {
                Ok(produced) => updates.extend(produced),
                Err(error) => {
                    self.problem(&doc_id, &error);
                    self.render_failed(&doc_id, None, &error, &actor);
                }
            }
            self.written(&doc_id);
        }
        updates
    }

    pub fn retry_renders(&mut self) -> Vec<LocalUpdate> {
        let failed = std::mem::take(&mut self.failed_renders);
        let mut updates = Vec::new();
        for (doc_id, actor) in failed {
            let result = match parse_doc_id(&doc_id) {
                Some(DocKind::Space) => self.reconcile_space(&actor),
                Some(DocKind::Object(key)) => {
                    let id = self.object_id_for_key(&key);
                    self.refresh_object(&id, &actor)
                }
                Some(DocKind::Board(id)) => self.refresh_board(&id, &actor),
                None => Ok(Vec::new()),
            };
            match result {
                Ok(produced) => updates.extend(produced),
                Err(error) => self.render_failed(&doc_id, None, &error, &actor),
            }
            self.written(&doc_id);
        }
        updates
    }

    pub fn recover(&mut self, actor: &SyncActor) -> Vec<LocalUpdate> {
        let marked = self.unwritten.clone();
        let mut updates = Vec::new();
        for (doc_id, hash) in &marked {
            let result = match parse_doc_id(doc_id) {
                Some(DocKind::Space) => self.reconcile_space(actor),
                Some(DocKind::Object(key)) => {
                    let id = self.object_id_for_key(&key);
                    match self.object_path(&id) {
                        Some(path) if self.content_hash(&path) == *hash && self.parses(&path) => {
                            self.render_object(&id, actor)
                        }
                        _ => Ok(Vec::new()),
                    }
                }
                Some(DocKind::Board(id)) => match self.board_path(&id) {
                    Some(path) if self.content_hash(&path) == *hash => {
                        self.render_board(&id, actor)
                    }
                    _ => Ok(Vec::new()),
                },
                None => Ok(Vec::new()),
            };
            match result {
                Ok(produced) => updates.extend(produced),
                Err(error) => {
                    self.problem(doc_id, &error);
                    self.render_failed(doc_id, None, &error, actor);
                }
            }
            self.written(doc_id);
        }
        let _ = self.flush_unwritten();
        updates
    }

    fn written(&mut self, doc_id: &str) {
        if !self.failed_renders.contains_key(doc_id)
            && !self.stale.contains_key(doc_id)
            && self.unwritten.remove(doc_id).is_some()
        {
            self.unwritten_changed = true;
        }
    }

    fn render_failed(
        &mut self,
        doc_id: &str,
        base: Option<Vec<u8>>,
        error: &SyncError,
        actor: &SyncActor,
    ) {
        if let Some(base) = base {
            self.stale.entry(doc_id.to_owned()).or_insert(base);
        }
        if !matches!(error, SyncError::Parse(_)) {
            self.failed_renders.insert(doc_id.to_owned(), actor.clone());
        }
    }

    fn content_hash(&self, relative: &str) -> String {
        fs::read(self.workspace.absolute_path(relative))
            .map(|bytes| revision_of(&bytes))
            .unwrap_or_default()
    }

    fn parses(&self, relative: &str) -> bool {
        let Some(text) = self.read_text(relative) else {
            return true;
        };
        match self.workspace.classify_path(relative) {
            Some(VaultFileKind::Object(object_type)) => parse_object_in(
                &self.workspace.space_description(),
                &text,
                object_type,
                stem_of(relative),
            )
            .is_ok(),
            _ => false,
        }
    }

    fn object_id_for_doc(&self, doc_id: &str) -> String {
        match parse_doc_id(doc_id) {
            Some(DocKind::Object(key)) => self.object_id_for_key(&key),
            _ => doc_id.to_owned(),
        }
    }

    fn object_path(&self, id: &str) -> Option<String> {
        if let Ok(Some(summary)) = self.workspace.object_summary(id) {
            return Some(summary.path);
        }
        self.docs
            .get(SPACE_DOC)
            .and_then(|space| object_entry(space, id))
            .map(|entry| entry.path)
    }

    fn board_path(&self, id: &str) -> Option<String> {
        self.docs
            .get(SPACE_DOC)
            .and_then(|space| board_entry(space, id))
            .filter(|entry| !entry.trashed)
            .map(|entry| entry.path)
    }

    fn take_plan_base(&mut self, doc_id: &str) {
        let Some(position) = self.plans.iter().position(|(known, _)| known == doc_id) else {
            return;
        };
        let (_, plan) = self.plans.remove(position);
        if let PlanKind::Object { base, .. } | PlanKind::Board { base, .. } = plan.kind {
            self.stale.entry(doc_id.to_owned()).or_insert(base);
        }
    }

    pub fn apply_local(&mut self, doc_id: &str, update: &[u8]) -> Result<(), SyncError> {
        if parse_doc_id(doc_id).is_none() {
            return Err(SyncError::Document(format!("unknown document '{doc_id}'")));
        }
        let doc_id = canonical_doc_id(doc_id);
        let doc = self.doc(&doc_id);
        apply_bytes(&doc, update)?;
        self.dirty.insert(doc_id);
        Ok(())
    }

    pub fn state_vector(&self, doc_id: &str) -> Vec<u8> {
        self.docs.get(doc_id).map_or_else(
            || StateVector::default().encode_v1(),
            |doc| doc.transact().state_vector().encode_v1(),
        )
    }

    fn object_id_for_key(&self, key: &str) -> String {
        if let Some(id) = self
            .docs
            .get(&object_doc_id(key))
            .and_then(object_head_id)
            .filter(|id| object_key(id) == key)
        {
            return id;
        }
        self.docs
            .get(SPACE_DOC)
            .and_then(|space| {
                object_entries(space)
                    .into_iter()
                    .map(|(id, _)| id)
                    .find(|id| object_key(id) == key)
            })
            .unwrap_or_else(|| key.to_owned())
    }

    pub fn known_doc_ids(&self) -> Vec<String> {
        let mut ids: HashSet<String> = self.docs.keys().cloned().collect();
        ids.insert(SPACE_DOC.to_owned());
        if let Some(space) = self.docs.get(SPACE_DOC) {
            ids.extend(
                object_entries(space)
                    .into_iter()
                    .map(|(id, _)| object_doc_id(&id)),
            );
            ids.extend(
                board_entries(space)
                    .into_iter()
                    .map(|(id, _)| board_doc_id(&id)),
            );
        }
        let mut ids: Vec<String> = ids
            .into_iter()
            .filter(|doc_id| is_valid_doc_id(doc_id))
            .collect();
        ids.sort();
        ids
    }

    pub fn take_problems(&mut self) -> Vec<String> {
        std::mem::take(&mut self.problems)
    }

    pub fn take_changed_objects(&mut self) -> Vec<String> {
        std::mem::take(&mut self.changed_objects)
    }

    fn object_touched(&mut self, id: &str) {
        if !self.changed_objects.iter().any(|known| known == id) {
            self.changed_objects.push(id.to_owned());
        }
    }

    pub fn local_attachment_changes(&mut self) -> Result<Vec<(String, PathBuf)>, SyncError> {
        let folder = self.workspace.absolute_path(ATTACHMENTS_FOLDER);
        let mut changed = Vec::new();
        for absolute in visible_files_under(&folder)? {
            let Some(inner) = relative_to(&folder, &absolute) else {
                continue;
            };
            let relative = format!("{ATTACHMENTS_FOLDER}/{inner}");
            let too_large = fs::metadata(&absolute)
                .map(|metadata| metadata.len() > LARGEST_ATTACHMENT_BYTES)
                .unwrap_or(true);
            if too_large || !is_safe_attachment_path(&relative) {
                continue;
            }
            let Some(hash) = self.file_hash(&relative) else {
                continue;
            };
            if self.attachment_hashes.get(&relative) != Some(&hash) {
                changed.push((relative, absolute));
            }
        }
        changed.sort();
        Ok(changed)
    }

    pub fn attachment_uploaded(
        &mut self,
        relative_path: &str,
        entry: &AttachmentEntry,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        if !is_safe_attachment_path(relative_path) {
            return Err(SyncError::Document(format!(
                "'{relative_path}' is not an attachment path"
            )));
        }
        self.attachment_hashes
            .insert(relative_path.to_owned(), entry.sha256.clone());
        self.store.set_attachment_hashes(&self.attachment_hashes)?;
        let space = self.doc(SPACE_DOC);
        let current = attachments(&space)
            .into_iter()
            .find(|(path, _)| path == relative_path)
            .map(|(_, current)| current);
        if current.as_ref() == Some(entry) {
            return Ok(Vec::new());
        }
        Ok(self
            .local_change(SPACE_DOC, |txn, doc| {
                set_attachment(txn, doc, relative_path, entry);
            })
            .into_iter()
            .collect())
    }

    pub fn attachment_downloaded(
        &mut self,
        relative_path: &str,
        entry: &AttachmentEntry,
    ) -> Result<(), SyncError> {
        self.attachment_hashes
            .insert(relative_path.to_owned(), entry.sha256.clone());
        self.store.set_attachment_hashes(&self.attachment_hashes)
    }

    pub fn attachment_needs(&self) -> Vec<(String, AttachmentEntry)> {
        let Some(space) = self.docs.get(SPACE_DOC) else {
            return Vec::new();
        };
        attachments(space)
            .into_iter()
            .filter(|(path, entry)| {
                if !is_safe_attachment_path(path) || entry.size > LARGEST_ATTACHMENT_BYTES {
                    return false;
                }
                match self.file_hash(path) {
                    None => true,
                    Some(local) if local == entry.sha256 => false,
                    Some(local) => self.attachment_hashes.get(path) == Some(&local),
                }
            })
            .collect()
    }

    fn file_hash(&self, relative: &str) -> Option<String> {
        let absolute = self.workspace.absolute_path(relative);
        let stamp = stamp_of(&absolute).ok()?;
        let mut cache = self
            .hash_cache
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if let Some((known, hash)) = cache.get(relative)
            && *known == stamp
        {
            return Some(hash.clone());
        }
        let hash = revision_of(&fs::read(&absolute).ok()?);
        cache.insert(relative.to_owned(), (stamp, hash.clone()));
        Some(hash)
    }

    fn problem(&mut self, path: &str, error: &SyncError) {
        self.problems.push(format!("{path}: {error}"));
    }

    fn doc(&mut self, doc_id: &str) -> Doc {
        self.docs
            .entry(doc_id.to_owned())
            .or_insert_with(new_doc)
            .clone()
    }

    fn local_change(
        &mut self,
        doc_id: &str,
        write: impl FnOnce(&mut TransactionMut, &Doc),
    ) -> Option<LocalUpdate> {
        let doc = self.doc(doc_id);
        let update = {
            let mut txn = doc.transact_mut();
            write(&mut txn, &doc);
            txn.has_changes().then(|| txn.encode_update_v1())
        }?;
        self.dirty.insert(doc_id.to_owned());
        Some(LocalUpdate {
            doc_id: doc_id.to_owned(),
            update,
        })
    }

    fn merge_against_base(
        &mut self,
        doc_id: &str,
        base: &[u8],
        write: impl FnOnce(&mut TransactionMut, &Doc),
    ) -> Result<(Option<LocalUpdate>, Vec<u8>), SyncError> {
        let doc = self.doc(doc_id);
        let temporary = Doc::with_options(Options {
            client_id: doc.client_id(),
            offset_kind: OffsetKind::Utf16,
            ..Options::default()
        });
        apply_bytes(&temporary, base)?;
        let update = {
            let mut txn = temporary.transact_mut();
            write(&mut txn, &temporary);
            txn.has_changes().then(|| txn.encode_update_v1())
        };
        let reflected = full_state(&temporary);
        let Some(update) = update else {
            return Ok((None, reflected));
        };
        apply_bytes(&doc, &update)?;
        self.dirty.insert(doc_id.to_owned());
        Ok((
            Some(LocalUpdate {
                doc_id: doc_id.to_owned(),
                update,
            }),
            reflected,
        ))
    }

    fn record_echo(&mut self, relative: &str) {
        if let Ok(bytes) = fs::read(self.workspace.absolute_path(relative)) {
            self.echo.insert(relative.to_owned(), revision_of(&bytes));
        }
    }

    fn is_echo(&mut self, relative: &str) -> bool {
        let Some(expected) = self.echo.remove(relative) else {
            return false;
        };
        fs::read(self.workspace.absolute_path(relative))
            .is_ok_and(|bytes| revision_of(&bytes) == expected)
    }

    fn read_text(&self, relative: &str) -> Option<String> {
        fs::read_to_string(self.workspace.absolute_path(relative)).ok()
    }

    fn exists(&self, relative: &str) -> bool {
        self.workspace.absolute_path(relative).exists()
    }

    fn object_changed(&mut self, id: &str) -> Result<Vec<LocalUpdate>, SyncError> {
        match self.workspace.object_document(id)? {
            Some((path, document)) => {
                if self.is_echo(&path) {
                    return Ok(Vec::new());
                }
                let local_actor = self.local_actor.clone();
                self.ingest_object(id, &path, document, &local_actor)
            }
            None => self.object_gone(id),
        }
    }

    fn object_gone(&mut self, id: &str) -> Result<Vec<LocalUpdate>, SyncError> {
        let space = self.doc(SPACE_DOC);
        let Some(entry) = object_entry(&space, id) else {
            return Ok(Vec::new());
        };
        if entry.trashed {
            return Ok(Vec::new());
        }
        if let Some(text) = self.read_text(&entry.path) {
            let fallback = match self.workspace.classify_path(&entry.path) {
                Some(VaultFileKind::Object(object_type)) => object_type,
                _ => return Ok(Vec::new()),
            };
            parse_object_in(
                &self.workspace.space_description(),
                &text,
                fallback,
                stem_of(&entry.path),
            )?;
            return Ok(Vec::new());
        }
        let trashed = SpaceEntry {
            trashed: true,
            ..entry
        };
        Ok(self
            .local_change(SPACE_DOC, |txn, doc| {
                set_object_entry(txn, doc, id, &trashed);
            })
            .into_iter()
            .collect())
    }

    fn persist_if_incomplete(
        &mut self,
        path: &str,
        document: &ObjectDocument,
    ) -> Result<(), SyncError> {
        let Some(VaultFileKind::Object(object_type)) = self.workspace.classify_path(path) else {
            return Ok(());
        };
        let Some(text) = self.read_text(path) else {
            return Ok(());
        };
        let parsed = parse_object_in(
            &self.workspace.space_description(),
            &text,
            object_type,
            stem_of(path),
        )?;
        if parsed.complete && parsed.document.id == document.id {
            return Ok(());
        }
        let written = self
            .workspace
            .write_synced_object(path, document, &self.local_actor)?;
        self.record_echo(&written);
        Ok(())
    }

    fn ingest_object(
        &mut self,
        id: &str,
        path: &str,
        document: ObjectDocument,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        self.persist_if_incomplete(path, &document)?;
        let mut updates = Vec::new();
        let entry = SpaceEntry {
            path: path.to_owned(),
            kind: document.object_type.as_str().to_owned(),
            trashed: false,
        };
        let space = self.doc(SPACE_DOC);
        if object_entry(&space, id).as_ref() != Some(&entry) {
            updates.extend(self.local_change(SPACE_DOC, |txn, doc| {
                set_object_entry(txn, doc, id, &entry);
            }));
        }
        let doc_id = object_doc_id(id);
        self.take_plan_base(&doc_id);
        match self.stale.remove(&doc_id) {
            Some(base) => {
                let (merged, reflected) = self.merge_against_base(&doc_id, &base, |txn, doc| {
                    write_object(txn, doc, &document);
                })?;
                updates.extend(merged);
                match self.render_object(id, actor) {
                    Ok(produced) => updates.extend(produced),
                    Err(error) => {
                        self.problem(path, &error);
                        self.render_failed(&doc_id, Some(reflected), &error, actor);
                    }
                }
            }
            None => updates.extend(self.local_change(&doc_id, |txn, doc| {
                write_object(txn, doc, &document);
            })),
        }
        Ok(updates)
    }

    fn refresh_object(
        &mut self,
        id: &str,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        if !self.stale.contains_key(&object_doc_id(id)) {
            return self.render_object(id, actor);
        }
        match self.workspace.object_document(id)? {
            Some((path, document)) => self.ingest_object(id, &path, document, actor),
            None => Ok(Vec::new()),
        }
    }

    fn refresh_board(
        &mut self,
        id: &str,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        if !self.stale.contains_key(&board_doc_id(id)) {
            return self.render_board(id, actor);
        }
        let Some(path) = self.board_path(id) else {
            return Ok(Vec::new());
        };
        match self.workspace.board_canvas(&path)? {
            Some(canvas) => self.ingest_board(id, &canvas, actor),
            None => Ok(Vec::new()),
        }
    }

    fn set_object_path(&mut self, id: &str, path: &str, kind: &str) -> Option<LocalUpdate> {
        let entry = SpaceEntry {
            path: path.to_owned(),
            kind: kind.to_owned(),
            trashed: false,
        };
        self.local_change(SPACE_DOC, |txn, doc| {
            set_object_entry(txn, doc, id, &entry);
        })
    }

    fn make_room(&mut self, path: &str, id: &str) -> Result<(), SyncError> {
        let Some(other) = self.workspace.object_summary_at(path)? else {
            return Ok(());
        };
        if other.id == id || id > other.id.as_str() {
            return Ok(());
        }
        let free = unique_relative_path(
            folder_of(path),
            stem_of(path),
            extension_of(path),
            |candidate| self.exists(candidate),
        );
        self.workspace
            .move_synced_file(&other.path, &free, &self.local_actor)?;
        Ok(())
    }

    fn render_object(
        &mut self,
        id: &str,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let space = self.doc(SPACE_DOC);
        let Some(entry) = object_entry(&space, id) else {
            return Ok(Vec::new());
        };
        if entry.trashed || !self.is_object_path(&entry.path) {
            return Ok(Vec::new());
        }
        let Some(doc) = self.docs.get(&object_doc_id(id)).cloned() else {
            return Ok(Vec::new());
        };
        let Some(mut object) = self.read_document(&doc) else {
            return Ok(Vec::new());
        };
        object.id = id.to_owned();
        let space = self.workspace.space_description();
        let text = render_object_in(&space, &object)?;
        let local = self
            .workspace
            .object_summary(id)?
            .map(|summary| summary.path);
        let target = match local {
            Some(path) => path,
            None => {
                if self.workspace.object_summary_at(&entry.path)?.is_none()
                    && let Some(existing) = self.read_text(&entry.path)
                {
                    let fallback = match space.classify(&entry.path) {
                        Some(VaultFileKind::Object(object_type)) => object_type,
                        _ => return Ok(Vec::new()),
                    };
                    match parse_object_in(&space, &existing, fallback, stem_of(&entry.path)) {
                        Ok(parsed) if parsed.has_id && parsed.document.id != id => {}
                        _ => return Ok(Vec::new()),
                    }
                }
                self.make_room(&entry.path, id)?;
                entry.path.clone()
            }
        };
        if self.read_text(&target).as_deref() == Some(text.as_str()) {
            return Ok(Vec::new());
        }
        let written = self
            .workspace
            .write_synced_object(&target, &object, actor)?;
        self.record_echo(&written);
        self.object_touched(id);
        if written != entry.path {
            return Ok(self
                .set_object_path(id, &written, object.object_type.as_str())
                .into_iter()
                .collect());
        }
        Ok(Vec::new())
    }

    fn render_space(
        &mut self,
        objects_before: &HashMap<String, SpaceEntry>,
        boards_before: &HashMap<String, SpaceEntry>,
        file_before: &Option<String>,
        actor: &SyncActor,
        planned: &HashSet<String>,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let mut updates = Vec::new();
        let mut failure = None;
        let mut described = false;
        match self.render_space_file(file_before, actor) {
            Ok((produced, changed)) => {
                updates.extend(produced);
                described = changed;
            }
            Err(error) => {
                self.problem(plec_core::space::SPACE_FILE, &error);
                failure = Some(error);
            }
        }
        let space = self.doc(SPACE_DOC);
        for (id, entry) in object_entries(&space) {
            if objects_before.get(&id) == Some(&entry) {
                continue;
            }
            match self.place_object(&id, &entry, actor, !planned.contains(&id)) {
                Ok(produced) => updates.extend(produced),
                Err(error) => {
                    self.problem(&entry.path, &error);
                    failure = Some(error);
                }
            }
        }
        for (id, entry) in board_entries(&space) {
            let before = boards_before.get(&id);
            if before == Some(&entry) {
                continue;
            }
            match self.place_board(&id, before, &entry, actor) {
                Ok(produced) => updates.extend(produced),
                Err(error) => {
                    self.problem(&entry.path, &error);
                    failure = Some(error);
                }
            }
        }
        if described {
            match self.reconcile_space(actor) {
                Ok(produced) => updates.extend(produced),
                Err(error) => failure = Some(error),
            }
        }
        if let Some(error) = failure {
            self.render_failed(SPACE_DOC, None, &error, actor);
        }
        Ok(updates)
    }

    fn reconcile_space(&mut self, actor: &SyncActor) -> Result<Vec<LocalUpdate>, SyncError> {
        if let Some(shared) = self.space_file_in_doc()
            && self.workspace.space_file_text()?.as_ref() != Some(&shared)
        {
            self.workspace
                .write_synced_space_file(Some(&shared), actor)?;
        }
        let space = self.doc(SPACE_DOC);
        let mut updates = Vec::new();
        for (id, entry) in object_entries(&space) {
            updates.extend(self.place_object(&id, &entry, actor, false)?);
            if !entry.trashed && self.workspace.object_summary(&id)?.is_none() {
                updates.extend(self.render_object(&id, actor)?);
            }
        }
        for (id, entry) in board_entries(&space) {
            if !self.is_board_path(&entry.path) {
                continue;
            }
            if entry.trashed {
                if self.exists(&entry.path) {
                    self.workspace.trash_synced_board(&entry.path, actor)?;
                }
            } else if !self.exists(&entry.path) {
                updates.extend(self.render_board(&id, actor)?);
            }
        }
        Ok(updates)
    }

    fn place_object(
        &mut self,
        id: &str,
        entry: &SpaceEntry,
        actor: &SyncActor,
        render: bool,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        if !self.is_object_path(&entry.path) {
            return Ok(Vec::new());
        }
        if entry.trashed {
            if self.workspace.object_summary(id)?.is_some() {
                self.workspace.set_synced_trashed(id, true, actor)?;
                self.object_touched(id);
            }
            return Ok(Vec::new());
        }
        let mut local = self
            .workspace
            .object_summary(id)?
            .map(|summary| summary.path);
        let mut restored = false;
        if local.is_none() {
            self.workspace.set_synced_trashed(id, false, actor)?;
            local = self
                .workspace
                .object_summary(id)?
                .map(|summary| summary.path);
            if let Some(path) = local.clone() {
                self.record_echo(&path);
                self.object_touched(id);
                restored = true;
            }
        }
        let mut updates = Vec::new();
        if let Some(path) = local
            && path != entry.path
        {
            let moved = self.workspace.move_synced_file(&path, &entry.path, actor)?;
            self.record_echo(&moved);
            self.object_touched(id);
            if moved != entry.path {
                updates.extend(self.set_object_path(id, &moved, &entry.kind));
            }
        }
        if render {
            updates.extend(self.render_placed(id, actor, restored)?);
        }
        Ok(updates)
    }

    fn render_placed(
        &mut self,
        id: &str,
        actor: &SyncActor,
        restored: bool,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let Some(path) = self
            .workspace
            .object_summary(id)?
            .map(|summary| summary.path)
        else {
            return self.render_object(id, actor);
        };
        if !self.parses(&path) {
            return Ok(Vec::new());
        }
        let expected = self
            .docs
            .get(&object_doc_id(id))
            .and_then(|doc| self.rendered_object(doc));
        let file = self.read_text(&path);
        if restored || expected.is_none() || file.is_none() || file == expected {
            return self.render_object(id, actor);
        }
        let Some((path, document)) = self.workspace.object_document(id)? else {
            return self.render_object(id, actor);
        };
        let local_actor = self.local_actor.clone();
        let mut updates = self.ingest_object(id, &path, document, &local_actor)?;
        updates.extend(self.render_object(id, actor)?);
        Ok(updates)
    }

    fn render_object_plan(
        &mut self,
        doc_id: &str,
        base: Vec<u8>,
        rendered: Option<String>,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let id = self.object_id_for_doc(doc_id);
        let doc = self.doc(doc_id);
        let file = self.object_path(&id).and_then(|path| self.read_text(&path));
        let outside =
            matches!((&file, &rendered), (Some(file), Some(rendered)) if file != rendered);
        if !outside {
            return match self.render_object(&id, actor) {
                Ok(produced) => Ok(produced),
                Err(error) => {
                    self.problem(doc_id, &error);
                    self.render_failed(doc_id, Some(base), &error, actor);
                    Ok(Vec::new())
                }
            };
        }
        if file == self.rendered_object(&doc) {
            return Ok(Vec::new());
        }
        self.stale.entry(doc_id.to_owned()).or_insert(base);
        match self.workspace.object_document(&id) {
            Ok(Some((path, document))) => self.ingest_object(&id, &path, document, actor),
            _ => Ok(Vec::new()),
        }
    }

    fn board_id_at(&mut self, path: &str) -> Option<String> {
        let space = self.doc(SPACE_DOC);
        board_entries(&space)
            .into_iter()
            .find(|(_, entry)| !entry.trashed && same_path(&entry.path, path))
            .map(|(id, _)| id)
    }

    fn new_board_id(&self, path: &str, taken: &HashSet<String>) -> String {
        let base = board_id_for_path(path);
        if !taken.contains(&base) {
            return base;
        }
        (2u32..)
            .map(|suffix| format!("{base} {suffix}"))
            .find(|candidate| !taken.contains(candidate))
            .unwrap_or(base)
    }

    fn reconcile_boards(&mut self) -> Result<Vec<LocalUpdate>, SyncError> {
        let local: Vec<String> = self
            .workspace
            .list_boards()?
            .into_iter()
            .map(|board| board.path)
            .collect();
        let space = self.doc(SPACE_DOC);
        let entries = board_entries(&space);
        let mut taken: HashSet<String> = entries.iter().map(|(id, _)| id.clone()).collect();
        let mut matched: HashSet<String> = HashSet::new();
        let mut wanted: Vec<(String, SpaceEntry)> = Vec::new();
        let mut unmatched: Vec<String> = Vec::new();
        for path in &local {
            let found = entries
                .iter()
                .filter(|(id, _)| !matched.contains(id))
                .find(|(_, entry)| same_path(&entry.path, path) && !entry.trashed)
                .or_else(|| {
                    entries
                        .iter()
                        .filter(|(id, _)| !matched.contains(id))
                        .find(|(_, entry)| same_path(&entry.path, path))
                });
            match found {
                Some((id, _)) => {
                    matched.insert(id.clone());
                    wanted.push((id.clone(), self.board_entry_for(path)));
                }
                None => unmatched.push(path.clone()),
            }
        }
        for path in unmatched {
            let canvas = self.workspace.board_canvas(&path).ok().flatten();
            let renamed = canvas.and_then(|canvas| {
                entries
                    .iter()
                    .filter(|(id, entry)| !matched.contains(id) && !self.exists(&entry.path))
                    .find(|(id, _)| {
                        self.docs
                            .get(&board_doc_id(id))
                            .and_then(read_board)
                            .is_some_and(|known| known == canvas)
                    })
                    .map(|(id, _)| id.clone())
            });
            let id = renamed.unwrap_or_else(|| self.new_board_id(&path, &taken));
            taken.insert(id.clone());
            matched.insert(id.clone());
            wanted.push((id, self.board_entry_for(&path)));
        }
        for (id, entry) in &entries {
            if !matched.contains(id) && !entry.trashed && !self.exists(&entry.path) {
                wanted.push((
                    id.clone(),
                    SpaceEntry {
                        trashed: true,
                        ..entry.clone()
                    },
                ));
            }
        }
        let current: HashMap<String, SpaceEntry> = entries.into_iter().collect();
        let changes: Vec<(String, SpaceEntry)> = wanted
            .into_iter()
            .filter(|(id, entry)| current.get(id) != Some(entry))
            .collect();
        if changes.is_empty() {
            return Ok(Vec::new());
        }
        Ok(self
            .local_change(SPACE_DOC, |txn, doc| {
                for (id, entry) in &changes {
                    set_board_entry(txn, doc, id, entry);
                }
            })
            .into_iter()
            .collect())
    }

    fn board_entry_for(&self, path: &str) -> SpaceEntry {
        SpaceEntry {
            path: path.to_owned(),
            kind: "board".to_owned(),
            trashed: false,
        }
    }

    fn board_changed(&mut self, path: &str) -> Result<Vec<LocalUpdate>, SyncError> {
        let mut updates = self.reconcile_boards()?;
        if !self.exists(path) || self.is_echo(path) {
            return Ok(updates);
        }
        let Some(id) = self.board_id_at(path) else {
            return Ok(updates);
        };
        if let Some(canvas) = self.workspace.board_canvas(path)? {
            let local_actor = self.local_actor.clone();
            updates.extend(self.ingest_board(&id, &canvas, &local_actor)?);
        }
        Ok(updates)
    }

    fn ingest_board(
        &mut self,
        id: &str,
        canvas: &Canvas,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let doc_id = board_doc_id(id);
        self.take_plan_base(&doc_id);
        match self.stale.remove(&doc_id) {
            Some(base) => {
                let (merged, reflected) = self
                    .merge_against_base(&doc_id, &base, |txn, doc| write_board(txn, doc, canvas))?;
                let mut updates: Vec<LocalUpdate> = merged.into_iter().collect();
                match self.render_board(id, actor) {
                    Ok(produced) => updates.extend(produced),
                    Err(error) => {
                        self.problem(&doc_id, &error);
                        self.render_failed(&doc_id, Some(reflected), &error, actor);
                    }
                }
                Ok(updates)
            }
            None => Ok(self
                .local_change(&doc_id, |txn, doc| write_board(txn, doc, canvas))
                .into_iter()
                .collect()),
        }
    }

    fn place_board(
        &mut self,
        id: &str,
        before: Option<&SpaceEntry>,
        entry: &SpaceEntry,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        if !self.is_board_path(&entry.path) {
            return Ok(Vec::new());
        }
        let previous = before
            .map(|before| before.path.clone())
            .filter(|path| self.exists(path));
        if entry.trashed {
            for path in previous.iter().chain(std::iter::once(&entry.path)) {
                if self.exists(path) {
                    self.workspace.trash_synced_board(path, actor)?;
                }
            }
            return Ok(Vec::new());
        }
        let mut updates = Vec::new();
        if let Some(path) = previous
            && path != entry.path
        {
            let moved = self.workspace.move_synced_file(&path, &entry.path, actor)?;
            self.record_echo(&moved);
            if moved != entry.path {
                let moved_entry = self.board_entry_for(&moved);
                updates.extend(self.local_change(SPACE_DOC, |txn, doc| {
                    set_board_entry(txn, doc, id, &moved_entry);
                }));
                return Ok(updates);
            }
        }
        updates.extend(self.render_board(id, actor)?);
        Ok(updates)
    }

    fn render_board(&mut self, id: &str, actor: &SyncActor) -> Result<Vec<LocalUpdate>, SyncError> {
        let space = self.doc(SPACE_DOC);
        let Some(entry) = board_entry(&space, id) else {
            return Ok(Vec::new());
        };
        if entry.trashed || !self.is_board_path(&entry.path) {
            return Ok(Vec::new());
        }
        let existing = self.read_text(&entry.path);
        let canvas = match self.docs.get(&board_doc_id(id)).and_then(read_board) {
            Some(canvas) => canvas,
            None if existing.is_none() => Canvas::default(),
            None => return Ok(Vec::new()),
        };
        if let Some(existing) = &existing
            && plec_core::board::parse_canvas(existing).is_err()
        {
            return Ok(Vec::new());
        }
        let text = render_canvas(&canvas)?;
        if existing.as_deref() == Some(text.as_str()) {
            return Ok(Vec::new());
        }
        let written = self
            .workspace
            .write_synced_board(&entry.path, &canvas, actor)?;
        self.record_echo(&written);
        Ok(Vec::new())
    }

    fn render_board_plan(
        &mut self,
        doc_id: &str,
        id: &str,
        base: Vec<u8>,
        rendered: Option<String>,
        actor: &SyncActor,
    ) -> Result<Vec<LocalUpdate>, SyncError> {
        let path = self.board_path(id);
        let file = path.as_deref().and_then(|path| self.read_text(path));
        let outside =
            matches!((&file, &rendered), (Some(file), Some(rendered)) if file != rendered);
        if !outside {
            return match self.render_board(id, actor) {
                Ok(produced) => Ok(produced),
                Err(error) => {
                    self.problem(doc_id, &error);
                    self.render_failed(doc_id, Some(base), &error, actor);
                    Ok(Vec::new())
                }
            };
        }
        let doc = self.doc(doc_id);
        if file == rendered_board(&doc) {
            return Ok(Vec::new());
        }
        self.stale.entry(doc_id.to_owned()).or_insert(base);
        let Some(path) = path else {
            return Ok(Vec::new());
        };
        match self.workspace.board_canvas(&path) {
            Ok(Some(canvas)) => self.ingest_board(id, &canvas, actor),
            _ => Ok(Vec::new()),
        }
    }
}
