mod boards;
mod import;
mod journal;
mod objects;
mod project;
mod space;
mod sync;
mod synced;
mod trash;
mod views;

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::activity::{ActivityAction, ActivityEntry, UndoSummary};
use crate::arxiv::{
    ArxivSource, DownloadProgress, attachment_name, looks_like_pdf, parse_arxiv_feed,
    parse_arxiv_reference,
};
use crate::board::Canvas;
use crate::doi::{DoiSource, arxiv_id_of_doi, parse_doi_metadata, parse_doi_reference};
use crate::error::{PlecError, PlecResult};
use crate::index::{
    BoardSummary, GraphData, Index, ListQuery, ObjectPage, ObjectSummary, SearchHit, Suggestion,
    TagCount, VaultCounts,
};
use crate::model::{ObjectRef, ObjectType, RelationType};
use crate::project::ProjectCache;
use crate::seed::{
    HYPOTHESIS_BOARD, Language, PIPELINE_BOARD, direction_seeds, hypothesis_canvas,
    hypothesis_seed, pipeline_canvas,
};
use crate::space::SPACE_FILE;
use crate::vault::{
    ATTACHMENTS_FOLDER, BOARD_EXTENSION, BOARDS_FOLDER, PLEC_FOLDER, TRASH_FOLDER, VaultPaths,
    adopt_legacy_folder, file_stem_for_title, is_effectively_empty, relative_to,
    unique_relative_path, write_atomic,
};
use crate::watch::{WatchHandle, watch_folder};

use import::draft_from_arxiv;
use objects::draft_from_seed;
use space::load_space_state;
use sync::Inner;

pub use project::NOT_A_PROJECT;
pub use space::{FieldDraft, FieldPatch, SpaceSetup, TypeDraft, TypePatch, identifier_from};
pub use synced::SyncActor;
pub use views::{
    BibtexFailure, BibtexImport, BoardItemDraft, BoardMove, BoardView, EdgeView, ImportOutcome,
    ItemView, ObjectDetail, ObjectDraft, ObjectPatch, RelationView, SectionView, TrashEntry,
    VaultChange, VaultObserver,
};

pub struct Workspace {
    root: PathBuf,
    watched_root: PathBuf,
    inner: Mutex<Inner>,
    observers: Mutex<Vec<Arc<dyn VaultObserver>>>,
    watcher: Mutex<Option<WatchHandle>>,
    actor: Mutex<Option<Actor>>,
    project: Mutex<ProjectCache>,
}

#[derive(Clone)]
pub(crate) struct Actor {
    pub name: String,
    pub session: String,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn open_index(paths: &VaultPaths) -> PlecResult<Index> {
    let index_file = paths.index_file();
    Index::open(&index_file).or_else(|_| {
        for suffix in ["", "-wal", "-shm"] {
            let mut name = index_file.clone().into_os_string();
            name.push(suffix);
            let _ = fs::remove_file(PathBuf::from(name));
        }
        Index::open(&index_file)
    })
}

fn resolved_root(root: &Path) -> PathBuf {
    if cfg!(windows) {
        root.to_path_buf()
    } else {
        fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf())
    }
}

impl Workspace {
    pub fn open(root: impl Into<PathBuf>, language: Language) -> PlecResult<Arc<Self>> {
        Self::open_with_starter_data(root, language, false)
    }

    pub fn open_with_starter_data(
        root: impl Into<PathBuf>,
        language: Language,
        seeds_starter_data: bool,
    ) -> PlecResult<Arc<Self>> {
        let root = root.into();
        let is_fresh = is_effectively_empty(&root);
        fs::create_dir_all(&root)?;
        let watched_root = resolved_root(&root);
        let paths = VaultPaths::new(watched_root.clone());
        adopt_legacy_folder(paths.root())?;
        let space = load_space_state(&paths);
        paths.ensure_layout(&space.description)?;
        let mut inner = Inner {
            index: open_index(&paths)?,
            paths,
            known: HashMap::new(),
            touched: None,
            space,
        };
        inner.load_known()?;
        let mut unobserved = Vec::new();
        inner.reconcile(None, &mut unobserved)?;
        if is_fresh && seeds_starter_data && inner.description().is_research() {
            inner.seed(language, &mut unobserved)?;
        }
        Ok(Arc::new(Self {
            root,
            watched_root,
            inner: Mutex::new(inner),
            observers: Mutex::new(Vec::new()),
            watcher: Mutex::new(None),
            actor: Mutex::new(None),
            project: Mutex::new(ProjectCache::default()),
        }))
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn absolute_path(&self, relative: &str) -> PathBuf {
        VaultPaths::new(self.root.clone()).absolute(relative)
    }

    pub fn backup_path(&self, relative: &str) -> PathBuf {
        VaultPaths::new(self.root.clone()).backup_of(relative)
    }

    pub fn subscribe(&self, observer: Arc<dyn VaultObserver>) {
        lock(&self.observers).push(observer);
    }

    pub fn unsubscribe(&self, observer: &Arc<dyn VaultObserver>) {
        lock(&self.observers).retain(|known| !Arc::ptr_eq(known, observer));
    }

    pub fn unsubscribe_all(&self) {
        lock(&self.observers).clear();
    }

    pub fn start_watching(self: &Arc<Self>) -> PlecResult<()> {
        let workspace = Arc::downgrade(self);
        let handle = watch_folder(&self.watched_root, move |paths| {
            if let Some(workspace) = workspace.upgrade() {
                workspace.handle_file_events(&paths);
            }
        })?;
        *lock(&self.watcher) = Some(handle);
        Ok(())
    }

    pub fn stop_watching(&self) {
        lock(&self.watcher).take();
    }

    fn notify(&self, mut changes: Vec<VaultChange>) {
        let mut seen: Vec<VaultChange> = Vec::with_capacity(changes.len());
        changes.retain(|change| {
            let is_new = !seen.contains(change);
            if is_new {
                seen.push(change.clone());
            }
            is_new
        });
        if changes.is_empty() {
            return;
        }
        let observers: Vec<Arc<dyn VaultObserver>> = lock(&self.observers).clone();
        for observer in observers {
            observer.vault_changed(&changes);
        }
    }

    fn mutate<T>(
        &self,
        work: impl FnOnce(&mut Inner, &mut Vec<VaultChange>) -> PlecResult<T>,
    ) -> PlecResult<T> {
        self.mutate_recorded(None, work)
    }

    fn mutate_as<T>(
        &self,
        action: ActivityAction,
        work: impl FnOnce(&mut Inner, &mut Vec<VaultChange>) -> PlecResult<T>,
    ) -> PlecResult<T> {
        self.mutate_recorded(Some(action), work)
    }

    fn mutate_recorded<T>(
        &self,
        action: Option<ActivityAction>,
        work: impl FnOnce(&mut Inner, &mut Vec<VaultChange>) -> PlecResult<T>,
    ) -> PlecResult<T> {
        let recorded =
            action.and_then(|action| lock(&self.actor).clone().map(|actor| (action, actor)));
        self.mutate_with(recorded, work)
    }

    fn mutate_by<T>(
        &self,
        action: ActivityAction,
        actor: &SyncActor,
        work: impl FnOnce(&mut Inner, &mut Vec<VaultChange>) -> PlecResult<T>,
    ) -> PlecResult<T> {
        let actor = Actor {
            name: actor.name.trim().to_owned(),
            session: actor.session.clone(),
        };
        self.mutate_with(Some((action, actor)), work)
    }

    fn mutate_with<T>(
        &self,
        recorded: Option<(ActivityAction, Actor)>,
        work: impl FnOnce(&mut Inner, &mut Vec<VaultChange>) -> PlecResult<T>,
    ) -> PlecResult<T> {
        let mut changes = Vec::new();
        let result = {
            let mut inner = lock(&self.inner);
            if recorded.is_some() {
                inner.touched = Some(Vec::new());
            }
            let result = work(&mut inner, &mut changes);
            let touched = inner.touched.take();
            if let (Some((action, actor)), Some(touched)) = (recorded, touched) {
                let _ = inner.record_activity(action, &actor, touched);
            }
            result
        };
        self.notify(changes);
        result
    }

    pub fn set_actor(&self, name: &str, session: &str) {
        *lock(&self.actor) = Some(Actor {
            name: name.trim().to_owned(),
            session: session.to_owned(),
        });
    }

    pub fn list_activity(&self, limit: u32) -> PlecResult<Vec<ActivityEntry>> {
        self.read(|inner| Ok(inner.activity_log().list(limit as usize)))
    }

    pub fn undo_activity(&self, id: &str) -> PlecResult<ActivityEntry> {
        self.mutate(|inner, changes| inner.undo_activity(id.trim(), changes))
    }

    pub fn undo_activity_session(&self, session: &str) -> PlecResult<UndoSummary> {
        let entries = self.read(|inner| Ok(inner.activity_log().session_newest_first(session)))?;
        let mut summary = UndoSummary::default();
        for entry in entries.iter().filter(|entry| !entry.undone) {
            match self.undo_activity(&entry.id) {
                Ok(_) => summary.undone += 1,
                Err(_) => summary.skipped += 1,
            }
        }
        Ok(summary)
    }

    fn read<T>(&self, work: impl FnOnce(&Inner) -> PlecResult<T>) -> PlecResult<T> {
        work(&lock(&self.inner))
    }

    fn relative_event_path(&self, path: &Path) -> Option<String> {
        relative_to(&self.watched_root, path).or_else(|| relative_to(&self.root, path))
    }

    pub fn handle_file_events(&self, paths: &[PathBuf]) {
        let mut candidates: Vec<(String, bool)> = Vec::new();
        let mut trash_changed = false;
        let mut activity_changed = false;
        let mut space_changed = false;
        let trash_prefix = format!("{PLEC_FOLDER}/{TRASH_FOLDER}");
        for path in paths {
            let Some(relative) = self.relative_event_path(path) else {
                continue;
            };
            if relative.starts_with(&trash_prefix) {
                trash_changed = true;
            } else if journal::is_activity_log(&relative) {
                activity_changed = true;
            } else if relative.split('/').any(|segment| segment.starts_with('.')) {
                continue;
            } else if relative.eq_ignore_ascii_case(SPACE_FILE) {
                space_changed = true;
            } else {
                let folder_event = path.is_dir() || !path.exists();
                candidates.push((relative, folder_event));
            }
        }
        if candidates.is_empty() && !trash_changed && !space_changed && !activity_changed {
            return;
        }
        let _ = self.mutate(|inner, changes| {
            if trash_changed {
                changes.push(VaultChange::TrashChanged);
            }
            if activity_changed {
                changes.push(VaultChange::ActivityChanged);
            }
            if space_changed {
                inner.reload_space(changes)?;
            }
            let mut scoped: Vec<String> = Vec::new();
            let mut needs_full_scan = false;
            for (relative, folder_event) in candidates {
                if inner.classify(&relative).is_some() {
                    scoped.push(relative);
                } else if folder_event && is_content_folder(inner, &relative) {
                    needs_full_scan = true;
                }
            }
            if needs_full_scan {
                inner.reconcile(None, changes)
            } else if scoped.is_empty() {
                Ok(())
            } else {
                inner.reconcile(Some(scoped), changes)
            }
        });
    }

    pub fn refresh(&self) -> PlecResult<()> {
        self.mutate(|inner, changes| inner.reconcile(None, changes))
    }

    pub fn rebuild_index(&self) -> PlecResult<VaultCounts> {
        self.mutate(|inner, changes| {
            inner.index.clear()?;
            inner.known.clear();
            let mut rebuilt = Vec::new();
            inner.reconcile(None, &mut rebuilt)?;
            changes.push(VaultChange::IndexRebuilt);
            inner.index.counts()
        })
    }

    pub fn create_object(&self, draft: ObjectDraft) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Created, |inner, changes| {
            let id = inner.create_object(draft, changes)?;
            inner.detail(&id)
        })
    }

    pub fn create_object_with_id(&self, id: &str, draft: ObjectDraft) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Created, |inner, changes| {
            let id = inner.create_object_with_id(id, draft, changes)?;
            inner.detail(&id)
        })
    }

    pub fn get_object(&self, id: &str) -> PlecResult<ObjectDetail> {
        self.read(|inner| inner.detail(id.trim()))
    }

    pub fn update_object(
        &self,
        id: &str,
        patch: ObjectPatch,
        expected_revision: &str,
    ) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Updated, |inner, changes| {
            inner.update_object(id.trim(), patch, expected_revision, changes)?;
            inner.detail(id.trim())
        })
    }

    pub fn link_objects(
        &self,
        source_id: &str,
        target_id: &str,
        relation_type: RelationType,
    ) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Linked, |inner, changes| {
            inner.link_objects(source_id.trim(), target_id.trim(), relation_type, changes)?;
            inner.detail(source_id.trim())
        })
    }

    pub fn unlink_objects(
        &self,
        source_id: &str,
        target_id: &str,
        relation_type: Option<RelationType>,
    ) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Unlinked, |inner, changes| {
            inner.unlink_objects(source_id.trim(), target_id.trim(), relation_type, changes)?;
            inner.detail(source_id.trim())
        })
    }

    pub fn object_summary(&self, id: &str) -> PlecResult<Option<ObjectSummary>> {
        self.read(|inner| {
            Ok(inner
                .index
                .summary(id.trim())?
                .map(|summary| inner.typed(summary)))
        })
    }

    pub fn object_summary_at(&self, path: &str) -> PlecResult<Option<ObjectSummary>> {
        self.read(|inner| match inner.index.locate_at(path)? {
            Some(located) => Ok(inner
                .index
                .summary(&located.id)?
                .map(|summary| inner.typed(summary))),
            None => Ok(None),
        })
    }

    pub fn list_objects(&self, query: &ListQuery) -> PlecResult<ObjectPage> {
        self.read(|inner| {
            let mut page = inner.index.list(query)?;
            page.items = page
                .items
                .into_iter()
                .map(|summary| inner.typed(summary))
                .collect();
            Ok(page)
        })
    }

    pub fn search(
        &self,
        text: &str,
        object_types: &[ObjectType],
        limit: u32,
    ) -> PlecResult<Vec<SearchHit>> {
        self.read(|inner| inner.index.search(text, object_types, limit))
    }

    pub fn resolve_link(&self, target: &str) -> PlecResult<Option<ObjectRef>> {
        self.read(|inner| inner.index.resolve_name(target))
    }

    pub fn suggest(&self, text: &str, limit: u32) -> PlecResult<Vec<Suggestion>> {
        self.read(|inner| inner.index.suggest(text, limit))
    }

    pub fn graph(&self, node_limit: u32) -> PlecResult<GraphData> {
        self.read(|inner| inner.index.graph(node_limit))
    }

    pub fn local_graph(&self, id: &str) -> PlecResult<GraphData> {
        self.read(|inner| inner.index.local_graph(id.trim()))
    }

    pub fn list_tags(&self) -> PlecResult<Vec<TagCount>> {
        self.read(|inner| inner.index.tags())
    }

    pub fn counts(&self) -> PlecResult<VaultCounts> {
        self.read(|inner| inner.index.counts())
    }

    pub fn trash_object(&self, id: &str) -> PlecResult<TrashEntry> {
        self.mutate_as(ActivityAction::Trashed, |inner, changes| {
            inner.trash_object(id.trim(), changes)
        })
    }

    pub fn restore_object(&self, id: &str) -> PlecResult<ObjectDetail> {
        self.mutate_as(ActivityAction::Restored, |inner, changes| {
            let restored = inner.restore_object(id.trim(), changes)?;
            inner.detail(&restored)
        })
    }

    pub fn list_trash(&self) -> PlecResult<Vec<TrashEntry>> {
        self.read(Inner::list_trash)
    }

    pub fn restore_trash_entry(&self, trash_path: &str) -> PlecResult<String> {
        self.mutate(|inner, changes| inner.restore_trash_entry(trash_path, changes))
    }

    pub fn delete_trash_entry(&self, trash_path: &str) -> PlecResult<()> {
        self.mutate(|inner, changes| inner.delete_trash_entry(trash_path, changes))
    }

    pub fn empty_trash(&self) -> PlecResult<usize> {
        self.mutate(Inner::empty_trash)
    }

    pub fn list_boards(&self) -> PlecResult<Vec<BoardSummary>> {
        self.read(|inner| inner.index.boards())
    }

    pub fn get_board(&self, board: &str) -> PlecResult<BoardView> {
        self.read(|inner| inner.board_view(&inner.resolve_board(board)?))
    }

    pub fn read_board(&self, board: &str) -> PlecResult<(String, Canvas, String)> {
        self.read(|inner| {
            let path = inner.resolve_board(board)?;
            let (canvas, revision) = inner.load_board(&path)?;
            Ok((path, canvas, revision))
        })
    }

    pub fn save_board(
        &self,
        board: &str,
        canvas: &Canvas,
        expected_revision: &str,
    ) -> PlecResult<String> {
        self.mutate_as(ActivityAction::BoardChanged, |inner, changes| {
            let path = inner.resolve_board(board)?;
            inner.save_board(&path, canvas, expected_revision, changes)
        })
    }

    pub fn create_board(&self, name: &str, sections: &[String]) -> PlecResult<BoardView> {
        self.mutate_as(ActivityAction::BoardCreated, |inner, changes| {
            let path = inner.create_board(name, sections, changes)?;
            inner.board_view(&path)
        })
    }

    pub fn rename_board(&self, board: &str, name: &str) -> PlecResult<BoardView> {
        self.mutate_as(ActivityAction::BoardRenamed, |inner, changes| {
            let path = inner.rename_board(board, name, changes)?;
            inner.board_view(&path)
        })
    }

    pub fn trash_board(&self, board: &str) -> PlecResult<TrashEntry> {
        self.mutate_as(ActivityAction::BoardTrashed, |inner, changes| {
            let path = inner.resolve_board(board)?;
            inner.trash_file(&path, changes)
        })
    }

    pub fn add_to_board(
        &self,
        board: &str,
        draft: &BoardItemDraft,
    ) -> PlecResult<(BoardView, String)> {
        self.mutate_as(ActivityAction::BoardChanged, |inner, changes| {
            let (path, item_id) = inner.add_to_board(board, draft, changes)?;
            Ok((inner.board_view(&path)?, item_id))
        })
    }

    pub fn connect_on_board(
        &self,
        board: &str,
        from: &str,
        to: &str,
        label: Option<&str>,
    ) -> PlecResult<(BoardView, String)> {
        self.mutate_as(ActivityAction::BoardChanged, |inner, changes| {
            let (path, edge_id) = inner.connect_on_board(board, from, to, label, changes)?;
            Ok((inner.board_view(&path)?, edge_id))
        })
    }

    pub fn move_board_items(&self, board: &str, moves: &[BoardMove]) -> PlecResult<BoardView> {
        self.mutate_as(ActivityAction::BoardChanged, |inner, changes| {
            let path = inner.move_board_items(board, moves, changes)?;
            inner.board_view(&path)
        })
    }

    pub fn remove_from_board(
        &self,
        board: &str,
        items: &[String],
    ) -> PlecResult<(BoardView, usize)> {
        self.mutate_as(ActivityAction::BoardChanged, |inner, changes| {
            let (path, removed) = inner.remove_from_board(board, items, changes)?;
            Ok((inner.board_view(&path)?, removed))
        })
    }

    fn require_papers(&self) -> PlecResult<()> {
        self.read(|inner| {
            if inner.description().has_type(&ObjectType::PAPER) {
                Ok(())
            } else {
                Err(PlecError::invalid(
                    "this space has no papers, add the paper type to space.yaml to import papers",
                ))
            }
        })
    }

    pub fn import_arxiv(
        &self,
        source: &dyn ArxivSource,
        reference: &str,
    ) -> PlecResult<ImportOutcome> {
        self.require_papers()?;
        let arxiv_id = parse_arxiv_reference(reference)?;
        let existing = self.read(|inner| inner.index.find_by_arxiv_id(&arxiv_id))?;
        if let Some(existing) = existing {
            return Ok(ImportOutcome {
                created: false,
                object: self.get_object(&existing)?,
            });
        }
        let entry = parse_arxiv_feed(&source.metadata_xml(&arxiv_id)?)?;
        self.mutate_as(ActivityAction::Imported, |inner, changes| {
            if let Some(existing) = inner.index.find_by_arxiv_id(&entry.arxiv_id)? {
                return Ok(ImportOutcome {
                    created: false,
                    object: inner.detail(&existing)?,
                });
            }
            let id = inner.create_object(draft_from_arxiv(&entry), changes)?;
            Ok(ImportOutcome {
                created: true,
                object: inner.detail(&id)?,
            })
        })
    }

    pub fn import_doi(&self, source: &dyn DoiSource, reference: &str) -> PlecResult<ImportOutcome> {
        self.require_papers()?;
        let doi = parse_doi_reference(reference)?;
        let existing = self.read(|inner| inner.index.find_by_doi(&doi))?;
        if let Some(existing) = existing {
            return Ok(ImportOutcome {
                created: false,
                object: self.get_object(&existing)?,
            });
        }
        let entry = parse_doi_metadata(&source.metadata_json(&doi)?, &doi)?;
        self.mutate_as(ActivityAction::Imported, |inner, changes| {
            inner.import_doi_entry(&entry, changes)
        })
    }

    pub fn import_reference(
        &self,
        arxiv: &dyn ArxivSource,
        doi: &dyn DoiSource,
        reference: &str,
    ) -> PlecResult<ImportOutcome> {
        match parse_doi_reference(reference) {
            Ok(found) => match arxiv_id_of_doi(&found) {
                Some(arxiv_id) => self.import_arxiv(arxiv, arxiv_id),
                None => self.import_doi(doi, &found),
            },
            Err(_) => self
                .import_arxiv(arxiv, reference)
                .map_err(|error| match error {
                    PlecError::InvalidArgument(_) => PlecError::invalid(format!(
                        "'{}' is neither an arXiv reference nor a DOI",
                        reference.trim()
                    )),
                    other => other,
                }),
        }
    }

    pub fn import_bibtex(&self, text: &str) -> PlecResult<BibtexImport> {
        self.require_papers()?;
        self.mutate_as(ActivityAction::Imported, |inner, changes| {
            inner.import_bibtex(text, changes)
        })
    }

    pub fn export_bibtex(&self, ids: Option<&[String]>) -> PlecResult<String> {
        self.read(|inner| inner.export_bibtex(ids))
    }

    pub fn citation(&self, id: &str) -> PlecResult<String> {
        self.read(|inner| inner.citation(id))
    }

    pub fn export_html(&self, title: &str, language: Language) -> PlecResult<String> {
        self.read(|inner| inner.export_html(title, language))
    }

    pub fn save_attachment(&self, suggested_name: &str, bytes: &[u8]) -> PlecResult<String> {
        if bytes.is_empty() {
            return Err(PlecError::invalid("the attachment is empty"));
        }
        let name = suggested_name.rsplit(['/', '\\']).next().unwrap_or("");
        let (stem, extension) = match name.rsplit_once('.') {
            Some((stem, extension))
                if !extension.is_empty()
                    && extension.len() <= 8
                    && extension.bytes().all(|byte| byte.is_ascii_alphanumeric()) =>
            {
                (stem, extension.to_lowercase())
            }
            _ => return Err(PlecError::invalid("the attachment needs a file extension")),
        };
        let stem = if stem.trim().is_empty() {
            "attachment".to_owned()
        } else {
            file_stem_for_title(stem)
        };
        let relative = unique_relative_path(ATTACHMENTS_FOLDER, &stem, &extension, |candidate| {
            self.absolute_path(candidate).exists()
        });
        write_atomic(&self.absolute_path(&relative), bytes)?;
        Ok(relative)
    }

    fn has_pdf_file(&self, detail: &ObjectDetail) -> bool {
        text_field_of(detail, "pdf").is_some_and(|relative| self.absolute_path(relative).is_file())
    }

    pub fn needs_pdf_download(&self, id: &str) -> PlecResult<bool> {
        let detail = self.get_object(id)?;
        Ok(detail.object_type == ObjectType::PAPER
            && text_field_of(&detail, "arxiv_id").is_some()
            && !self.has_pdf_file(&detail))
    }

    pub fn download_pdf(&self, source: &dyn ArxivSource, id: &str) -> PlecResult<ObjectDetail> {
        self.download_pdf_reporting(source, id, &|_| {})
    }

    pub fn download_pdf_reporting(
        &self,
        source: &dyn ArxivSource,
        id: &str,
        progress: &dyn Fn(DownloadProgress),
    ) -> PlecResult<ObjectDetail> {
        let id = id.trim();
        let detail = self.get_object(id)?;
        if self.has_pdf_file(&detail) {
            return Ok(detail);
        }
        let arxiv_id = text_field_of(&detail, "arxiv_id")
            .ok_or_else(|| PlecError::invalid("this object has no arXiv identifier"))?
            .to_owned();
        let relative = format!("{ATTACHMENTS_FOLDER}/{}", attachment_name(&arxiv_id));
        let absolute = self.absolute_path(&relative);
        if !absolute.is_file() {
            let bytes = source.pdf_reporting(&arxiv_id, progress)?;
            write_atomic(&absolute, &bytes)?;
        }
        self.mutate(|inner, changes| {
            inner.attach_pdf(id, &relative, changes)?;
            inner.detail(id)
        })
    }

    pub fn attach_pdf(
        &self,
        id: &str,
        suggested_name: &str,
        bytes: &[u8],
    ) -> PlecResult<ObjectDetail> {
        let id = id.trim();
        let detail = self.get_object(id)?;
        if detail.object_type != ObjectType::PAPER {
            return Err(PlecError::invalid(format!(
                "'{}' is not a paper, only papers have a PDF",
                detail.title
            )));
        }
        if !looks_like_pdf(bytes) {
            return Err(PlecError::invalid("this file is not a PDF document"));
        }
        let relative =
            self.save_attachment(&pdf_file_name(suggested_name, &detail.title), bytes)?;
        self.mutate(|inner, changes| {
            inner.attach_pdf(id, &relative, changes)?;
            inner.detail(id)
        })
    }
}

fn text_field_of<'a>(detail: &'a ObjectDetail, name: &str) -> Option<&'a str> {
    detail
        .fields
        .get(name)
        .and_then(|value| value.as_text())
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn pdf_file_name(suggested_name: &str, title: &str) -> String {
    let name = suggested_name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("")
        .trim();
    let stem = match name.rsplit_once('.') {
        Some((stem, extension)) if extension.eq_ignore_ascii_case("pdf") => stem.trim(),
        _ => name,
    };
    let stem = if stem.is_empty() { title } else { stem };
    format!("{stem}.pdf")
}

fn is_content_folder(inner: &Inner, relative: &str) -> bool {
    let first = relative.split('/').next().unwrap_or(relative);
    inner.description().is_content_folder(first)
}

impl Inner {
    fn typed(&self, mut summary: ObjectSummary) -> ObjectSummary {
        self.description()
            .conform_fields(&summary.object_type, &mut summary.fields);
        summary
    }

    fn seed(&mut self, language: Language, changes: &mut Vec<VaultChange>) -> PlecResult<()> {
        for direction in direction_seeds(language) {
            self.create_object(draft_from_seed(direction), changes)?;
        }
        let hypothesis_id =
            self.create_object(draft_from_seed(hypothesis_seed(language)), changes)?;
        let hypothesis = self
            .index
            .locate(&hypothesis_id)?
            .ok_or_else(|| PlecError::not_found("seeded hypothesis"))?;
        self.store_board(
            &format!("{BOARDS_FOLDER}/{PIPELINE_BOARD}.{BOARD_EXTENSION}"),
            &pipeline_canvas(language),
            changes,
        )?;
        self.store_board(
            &format!("{BOARDS_FOLDER}/{HYPOTHESIS_BOARD}.{BOARD_EXTENSION}"),
            &hypothesis_canvas(language, &hypothesis.path, &hypothesis_id),
            changes,
        )?;
        Ok(())
    }
}
