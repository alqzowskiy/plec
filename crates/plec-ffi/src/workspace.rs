use std::sync::{Arc, OnceLock};

use plec_core as core;
use plec_core::arxiv::HttpArxivSource;
use plec_core::doi::HttpDoiSource;

use crate::board::{BoardDocument, BoardEdge, BoardNode, document_from, merged_canvas};
use crate::error::PlecOutcome;
use crate::types::{
    ActivityEntry, BibtexImport, BoardSummary, GraphData, GraphEdge, GraphNode, ImportOutcome,
    Language, ListQuery, ObjectDetail, ObjectDraft, ObjectPage, ObjectPatch, ObjectRef, ObjectType,
    RelationType, SearchHit, Suggestion, TagCount, TrashEntry, UndoSummary, VaultChange,
    VaultCounts,
};

#[uniffi::export(foreign)]
pub trait VaultObserver: Send + Sync {
    fn vault_changed(&self, changes: Vec<VaultChange>);
}

#[uniffi::export(foreign)]
pub trait PdfDownloadObserver: Send + Sync {
    fn progress_changed(&self, received: u64, total: Option<u64>);
}

struct ObserverBridge {
    observer: Arc<dyn VaultObserver>,
}

impl core::VaultObserver for ObserverBridge {
    fn vault_changed(&self, changes: &[core::VaultChange]) {
        self.observer
            .vault_changed(changes.iter().cloned().map(Into::into).collect());
    }
}

fn graph_data_from(graph: core::GraphData) -> GraphData {
    GraphData {
        nodes: graph
            .nodes
            .into_iter()
            .map(|node| GraphNode {
                id: node.id,
                object_type: node.object_type.into(),
                title: node.title,
                degree: node.degree,
            })
            .collect(),
        edges: graph
            .edges
            .into_iter()
            .map(|edge| GraphEdge {
                source: edge.source,
                target: edge.target,
                kind: edge.kind,
            })
            .collect(),
        total_nodes: graph.total_nodes,
    }
}

#[derive(uniffi::Object)]
pub struct Workspace {
    inner: Arc<core::Workspace>,
    arxiv: OnceLock<HttpArxivSource>,
    doi: OnceLock<HttpDoiSource>,
}

impl Workspace {
    pub(crate) fn core(&self) -> &Arc<core::Workspace> {
        &self.inner
    }

    fn arxiv_source(&self) -> PlecOutcome<&HttpArxivSource> {
        if let Some(source) = self.arxiv.get() {
            return Ok(source);
        }
        let created = HttpArxivSource::new()?;
        Ok(self.arxiv.get_or_init(|| created))
    }

    fn doi_source(&self) -> PlecOutcome<&HttpDoiSource> {
        if let Some(source) = self.doi.get() {
            return Ok(source);
        }
        let created = HttpDoiSource::new()?;
        Ok(self.doi.get_or_init(|| created))
    }

    fn document(&self, path: String) -> PlecOutcome<BoardDocument> {
        let (path, canvas, revision) = self.inner.read_board(&path)?;
        Ok(document_from(&self.inner, path, &canvas, revision))
    }
}

#[uniffi::export]
impl Workspace {
    #[uniffi::constructor]
    pub fn open(
        path: String,
        language: Language,
        seeds_starter_data: bool,
    ) -> PlecOutcome<Arc<Self>> {
        let inner =
            core::Workspace::open_with_starter_data(path, language.into(), seeds_starter_data)?;
        Ok(Arc::new(Self {
            inner,
            arxiv: OnceLock::new(),
            doi: OnceLock::new(),
        }))
    }

    pub fn root_path(&self) -> String {
        self.inner.root().display().to_string()
    }

    pub fn absolute_path(&self, relative: String) -> String {
        self.inner.absolute_path(&relative).display().to_string()
    }

    pub fn backup_path(&self, relative: String) -> String {
        self.inner.backup_path(&relative).display().to_string()
    }

    pub fn subscribe(&self, observer: Arc<dyn VaultObserver>) {
        self.inner.subscribe(Arc::new(ObserverBridge { observer }));
    }

    pub fn unsubscribe_all(&self) {
        self.inner.unsubscribe_all();
    }

    pub fn start_watching(&self) -> PlecOutcome<()> {
        Ok(self.inner.start_watching()?)
    }

    pub fn stop_watching(&self) {
        self.inner.stop_watching();
    }

    pub fn refresh(&self) -> PlecOutcome<()> {
        Ok(self.inner.refresh()?)
    }

    pub fn rebuild_index(&self) -> PlecOutcome<VaultCounts> {
        self.inner.rebuild_index()?;
        self.counts()
    }

    pub fn counts(&self) -> PlecOutcome<VaultCounts> {
        let counts = self.inner.counts()?;
        let trashed = self.inner.list_trash()?.len() as u64;
        Ok(VaultCounts {
            papers: counts.papers,
            concepts: counts.concepts,
            ideas: counts.ideas,
            directions: counts.directions,
            boards: counts.boards,
            trashed,
        })
    }

    pub fn list_objects(&self, query: ListQuery) -> PlecOutcome<ObjectPage> {
        Ok(self.inner.list_objects(&query.into())?.into())
    }

    pub fn search(
        &self,
        text: String,
        object_types: Vec<ObjectType>,
        limit: u32,
    ) -> PlecOutcome<Vec<SearchHit>> {
        let object_types: Vec<core::ObjectType> =
            object_types.into_iter().map(Into::into).collect();
        let hits = self.inner.search(&text, &object_types, limit)?;
        Ok(hits.into_iter().map(Into::into).collect())
    }

    pub fn suggest(&self, text: String, limit: u32) -> PlecOutcome<Vec<Suggestion>> {
        let suggestions = self.inner.suggest(&text, limit)?;
        Ok(suggestions.into_iter().map(Into::into).collect())
    }

    pub fn resolve_link(&self, target: String) -> PlecOutcome<Option<ObjectRef>> {
        Ok(self.inner.resolve_link(&target)?.map(Into::into))
    }

    pub fn graph(&self, node_limit: u32) -> PlecOutcome<GraphData> {
        Ok(graph_data_from(self.inner.graph(node_limit)?))
    }

    pub fn local_graph(&self, id: String) -> PlecOutcome<GraphData> {
        Ok(graph_data_from(self.inner.local_graph(&id)?))
    }

    pub fn list_tags(&self) -> PlecOutcome<Vec<TagCount>> {
        let tags = self.inner.list_tags()?;
        Ok(tags
            .into_iter()
            .map(|tag| TagCount {
                tag: tag.tag,
                count: tag.count,
            })
            .collect())
    }

    pub fn get_object(&self, id: String) -> PlecOutcome<ObjectDetail> {
        Ok(self.inner.get_object(&id)?.into())
    }

    pub fn create_object(&self, draft: ObjectDraft) -> PlecOutcome<ObjectDetail> {
        Ok(self.inner.create_object(draft.into())?.into())
    }

    pub fn create_object_with_id(
        &self,
        id: String,
        draft: ObjectDraft,
    ) -> PlecOutcome<ObjectDetail> {
        Ok(self.inner.create_object_with_id(&id, draft.into())?.into())
    }

    pub fn update_object(
        &self,
        id: String,
        patch: ObjectPatch,
        expected_revision: String,
    ) -> PlecOutcome<ObjectDetail> {
        Ok(self
            .inner
            .update_object(&id, patch.into(), &expected_revision)?
            .into())
    }

    pub fn link_objects(
        &self,
        source_id: String,
        target_id: String,
        relation_type: RelationType,
    ) -> PlecOutcome<ObjectDetail> {
        Ok(self
            .inner
            .link_objects(&source_id, &target_id, relation_type.into())?
            .into())
    }

    pub fn unlink_objects(
        &self,
        source_id: String,
        target_id: String,
        relation_type: Option<RelationType>,
    ) -> PlecOutcome<ObjectDetail> {
        Ok(self
            .inner
            .unlink_objects(&source_id, &target_id, relation_type.map(Into::into))?
            .into())
    }

    pub fn trash_object(&self, id: String) -> PlecOutcome<TrashEntry> {
        Ok(self.inner.trash_object(&id)?.into())
    }

    pub fn restore_object(&self, id: String) -> PlecOutcome<ObjectDetail> {
        Ok(self.inner.restore_object(&id)?.into())
    }

    pub fn list_trash(&self) -> PlecOutcome<Vec<TrashEntry>> {
        let entries = self.inner.list_trash()?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    pub fn restore_trash_entry(&self, trash_path: String) -> PlecOutcome<String> {
        Ok(self.inner.restore_trash_entry(&trash_path)?)
    }

    pub fn delete_trash_entry(&self, trash_path: String) -> PlecOutcome<()> {
        Ok(self.inner.delete_trash_entry(&trash_path)?)
    }

    pub fn empty_trash(&self) -> PlecOutcome<u64> {
        Ok(self.inner.empty_trash()? as u64)
    }

    pub fn list_boards(&self) -> PlecOutcome<Vec<BoardSummary>> {
        let boards = self.inner.list_boards()?;
        Ok(boards.into_iter().map(Into::into).collect())
    }

    pub fn read_board(&self, board: String) -> PlecOutcome<BoardDocument> {
        self.document(board)
    }

    pub fn save_board(
        &self,
        board: String,
        nodes: Vec<BoardNode>,
        edges: Vec<BoardEdge>,
        expected_revision: String,
    ) -> PlecOutcome<BoardDocument> {
        let (path, current, _) = self.inner.read_board(&board)?;
        let canvas = merged_canvas(&current, nodes, edges);
        let revision = self.inner.save_board(&path, &canvas, &expected_revision)?;
        Ok(document_from(&self.inner, path, &canvas, revision))
    }

    pub fn create_board(&self, name: String, sections: Vec<String>) -> PlecOutcome<BoardDocument> {
        let view = self.inner.create_board(&name, &sections)?;
        self.document(view.path)
    }

    pub fn rename_board(&self, board: String, name: String) -> PlecOutcome<BoardDocument> {
        let view = self.inner.rename_board(&board, &name)?;
        self.document(view.path)
    }

    pub fn trash_board(&self, board: String) -> PlecOutcome<TrashEntry> {
        Ok(self.inner.trash_board(&board)?.into())
    }

    pub fn import_arxiv(&self, reference: String) -> PlecOutcome<ImportOutcome> {
        let outcome = self.inner.import_arxiv(self.arxiv_source()?, &reference)?;
        Ok(ImportOutcome {
            created: outcome.created,
            object: outcome.object.into(),
        })
    }

    pub fn download_pdf(
        &self,
        id: String,
        observer: Option<Arc<dyn PdfDownloadObserver>>,
    ) -> PlecOutcome<ObjectDetail> {
        let source = self.arxiv_source()?;
        let detail = match observer {
            Some(observer) => self
                .inner
                .download_pdf_reporting(source, &id, &|progress| {
                    observer.progress_changed(progress.received, progress.total);
                })?,
            None => self.inner.download_pdf(source, &id)?,
        };
        Ok(detail.into())
    }

    pub fn needs_pdf_download(&self, id: String) -> PlecOutcome<bool> {
        Ok(self.inner.needs_pdf_download(&id)?)
    }

    pub fn attach_pdf(
        &self,
        id: String,
        suggested_name: String,
        bytes: Vec<u8>,
    ) -> PlecOutcome<ObjectDetail> {
        Ok(self.inner.attach_pdf(&id, &suggested_name, &bytes)?.into())
    }

    pub fn import_reference(&self, reference: String) -> PlecOutcome<ImportOutcome> {
        let outcome =
            self.inner
                .import_reference(self.arxiv_source()?, self.doi_source()?, &reference)?;
        Ok(ImportOutcome {
            created: outcome.created,
            object: outcome.object.into(),
        })
    }

    pub fn import_bibtex(&self, text: String) -> PlecOutcome<BibtexImport> {
        Ok(self.inner.import_bibtex(&text)?.into())
    }

    pub fn export_bibtex(&self, ids: Option<Vec<String>>) -> PlecOutcome<String> {
        Ok(self.inner.export_bibtex(ids.as_deref())?)
    }

    pub fn citation(&self, id: String) -> PlecOutcome<String> {
        Ok(self.inner.citation(&id)?)
    }

    pub fn export_html(&self, title: String, language: Language) -> PlecOutcome<String> {
        Ok(self.inner.export_html(&title, language.into())?)
    }

    pub fn save_attachment(&self, suggested_name: String, bytes: Vec<u8>) -> PlecOutcome<String> {
        Ok(self.inner.save_attachment(&suggested_name, &bytes)?)
    }

    pub fn set_actor(&self, name: String, session: String) {
        self.inner.set_actor(&name, &session);
    }

    pub fn list_activity(&self, limit: u32) -> PlecOutcome<Vec<ActivityEntry>> {
        let entries = self.inner.list_activity(limit)?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    pub fn undo_activity(&self, id: String) -> PlecOutcome<ActivityEntry> {
        Ok(self.inner.undo_activity(&id)?.into())
    }

    pub fn undo_activity_session(&self, session: String) -> PlecOutcome<UndoSummary> {
        let summary = self.inner.undo_activity_session(&session)?;
        Ok(UndoSummary {
            undone: summary.undone,
            skipped: summary.skipped,
        })
    }
}
