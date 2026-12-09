pub mod activity;
pub mod agents;
pub mod arxiv;
pub mod bibtex;
pub mod board;
pub mod changelog;
pub mod clock;
pub mod doi;
pub mod error;
pub mod export;
pub mod frontmatter;
pub mod index;
pub mod links;
pub mod model;
pub mod schema;
pub mod seed;
pub mod settings;
pub mod update;
pub mod vault;
pub mod watch;
pub mod workspace;

pub use activity::{ActivityAction, ActivityEntry, SubjectKind, UndoSummary};
pub use error::{PlecError, PlecResult};
pub use index::{
    Backlink, BoardRef, BoardSummary, GraphData, GraphEdge, GraphNode, ListQuery, ObjectPage,
    ObjectSummary, OutgoingLink, SearchHit, SortKey, Suggestion, TagCount, VaultCounts,
};
pub use model::{
    FieldMap, FieldValue, ObjectDocument, ObjectRef, ObjectType, Relation, RelationType,
};
pub use seed::Language;
pub use workspace::{
    BibtexFailure, BibtexImport, BoardItemDraft, BoardMove, BoardView, ImportOutcome, ObjectDetail,
    ObjectDraft, ObjectPatch, SyncActor, TrashEntry, VaultChange, VaultObserver, Workspace,
};

pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[cfg(test)]
mod tests {
    use super::version;

    #[test]
    fn version_follows_semver_shape() {
        let parts: Vec<&str> = version().split('.').collect();
        assert_eq!(parts.len(), 3);
        assert!(parts.iter().all(|part| part.parse::<u32>().is_ok()));
    }
}
