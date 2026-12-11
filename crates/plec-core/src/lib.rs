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
pub mod project;
pub mod schema;
pub mod seed;
pub mod settings;
pub mod space;
pub mod update;
pub mod vault;
pub mod watch;
pub mod workspace;

pub use activity::{ActivityAction, ActivityEntry, SubjectKind, UndoSummary};
pub use error::{PlecError, PlecResult};
pub use index::{
    Backlink, BoardRef, BoardSummary, FieldFilter, GraphData, GraphEdge, GraphNode, ListQuery,
    ObjectPage, ObjectSummary, OutgoingLink, SearchHit, SortKey, Suggestion, TagCount, TypeCount,
    VaultCounts,
};
pub use model::{
    BuiltinKind, FieldMap, FieldValue, ObjectDocument, ObjectRef, ObjectType, Relation,
    RelationType,
};
pub use project::{
    Freshness, NoteStaleness, ProjectReport, ProjectStatus, RootState, SourceState, StaleReason,
};
pub use schema::{FieldDefinition, FieldKind, FieldPlacement};
pub use seed::Language;
pub use space::{
    DescriptionSource, ProjectSettings, SpaceDescription, SpacePreset, SpaceState, TypeColor,
    TypeDefinition, TypeView,
};
pub use workspace::{
    BibtexFailure, BibtexImport, BoardItemDraft, BoardMove, BoardView, FieldDraft, FieldPatch,
    ImportOutcome, ObjectDetail, ObjectDraft, ObjectPatch, SpaceSetup, SyncActor, TrashEntry,
    TypeDraft, TypePatch, VaultChange, VaultObserver, Workspace,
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
