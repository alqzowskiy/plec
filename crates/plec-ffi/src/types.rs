use std::hash::{Hash, Hasher};

use plec_core as core;
use plec_core::agents;
use plec_core::schema;

pub use plec_core::ObjectType;

uniffi::custom_type!(ObjectType, String, {
    remote,
    lower: |object_type| object_type.as_str().to_owned(),
    try_lift: |id| ObjectType::new(&id)
        .map_err(|error| uniffi::deps::anyhow::anyhow!(error.to_string())),
});

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum RelationType {
    RelatesTo,
    Supports,
    Contradicts,
    BuildsOn,
    PartOf,
}

mirror_enum!(
    RelationType,
    core::RelationType,
    [RelatesTo, Supports, Contradicts, BuildsOn, PartOf]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum Language {
    English,
    Russian,
}

mirror_enum!(Language, core::Language, [English, Russian]);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum SortKey {
    Title,
    Year,
    Created,
    Updated,
    Status,
    Stance,
    Directions,
}

mirror_enum!(
    SortKey,
    core::SortKey,
    [Title, Year, Created, Updated, Status, Stance, Directions]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FieldKind {
    Text,
    LongText,
    Integer,
    List,
    Choice,
    Number,
    Date,
    Checkbox,
    Url,
}

mirror_enum!(
    FieldKind,
    schema::FieldKind,
    [
        Text, LongText, Integer, List, Choice, Number, Date, Checkbox, Url
    ]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FieldPlacement {
    Property,
    WhenSet,
    Body,
}

mirror_enum!(
    FieldPlacement,
    schema::FieldPlacement,
    [Property, WhenSet, Body]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum AgentClient {
    ClaudeDesktop,
    ClaudeCode,
    Codex,
    GeminiCli,
    Cursor,
    VisualStudioCode,
    Windsurf,
}

mirror_enum!(
    AgentClient,
    agents::AgentClient,
    [
        ClaudeDesktop,
        ClaudeCode,
        Codex,
        GeminiCli,
        Cursor,
        VisualStudioCode,
        Windsurf
    ]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ConnectionState {
    ClientNotFound,
    NotConnected,
    ConnectedDifferently,
    Connected,
}

mirror_enum!(
    ConnectionState,
    agents::ConnectionState,
    [
        ClientNotFound,
        NotConnected,
        ConnectedDifferently,
        Connected
    ]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum DiffKind {
    Unchanged,
    Added,
    Removed,
    Skipped,
}

mirror_enum!(
    DiffKind,
    agents::DiffKind,
    [Unchanged, Added, Removed, Skipped]
);

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FieldValue {
    Text { value: String },
    Integer { value: i64 },
    List { values: Vec<String> },
    Number { value: f64 },
    Bool { value: bool },
    Date { value: String },
}

impl PartialEq for FieldValue {
    fn eq(&self, other: &Self) -> bool {
        core::FieldValue::from(self.clone()) == core::FieldValue::from(other.clone())
    }
}

impl Eq for FieldValue {}

impl Hash for FieldValue {
    fn hash<H: Hasher>(&self, state: &mut H) {
        core::FieldValue::from(self.clone()).hash(state);
    }
}

impl From<core::FieldValue> for FieldValue {
    fn from(value: core::FieldValue) -> Self {
        match value {
            core::FieldValue::Text(value) => FieldValue::Text { value },
            core::FieldValue::Integer(value) => FieldValue::Integer { value },
            core::FieldValue::List(values) => FieldValue::List { values },
            core::FieldValue::Number(value) => FieldValue::Number { value },
            core::FieldValue::Bool(value) => FieldValue::Bool { value },
            core::FieldValue::Date(value) => FieldValue::Date { value },
        }
    }
}

impl From<FieldValue> for core::FieldValue {
    fn from(value: FieldValue) -> Self {
        match value {
            FieldValue::Text { value } => core::FieldValue::Text(value),
            FieldValue::Integer { value } => core::FieldValue::Integer(value),
            FieldValue::List { values } => core::FieldValue::List(values),
            FieldValue::Number { value } => core::FieldValue::Number(value),
            FieldValue::Bool { value } => core::FieldValue::Bool(value),
            FieldValue::Date { value } => core::FieldValue::Date(value),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct Field {
    pub name: String,
    pub value: FieldValue,
}

pub fn fields_from(map: core::FieldMap) -> Vec<Field> {
    map.into_iter()
        .map(|(name, value)| Field {
            name,
            value: value.into(),
        })
        .collect()
}

pub fn field_map_from(fields: Vec<Field>) -> core::FieldMap {
    fields
        .into_iter()
        .map(|field| (field.name, field.value.into()))
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FieldSpec {
    pub name: String,
    pub kind: FieldKind,
    pub choices: Vec<String>,
    pub default_choice: Option<String>,
    pub placement: FieldPlacement,
}

impl From<&schema::FieldSpec> for FieldSpec {
    fn from(spec: &schema::FieldSpec) -> Self {
        Self {
            name: spec.name.to_owned(),
            kind: spec.kind.into(),
            choices: spec
                .choices
                .iter()
                .map(|choice| (*choice).to_owned())
                .collect(),
            default_choice: spec.default_choice.map(str::to_owned),
            placement: spec.placement.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ObjectRef {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
}

impl From<core::ObjectRef> for ObjectRef {
    fn from(reference: core::ObjectRef) -> Self {
        Self {
            id: reference.id,
            object_type: reference.object_type.into(),
            title: reference.title,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ObjectSummary {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub revision: String,
    pub created: String,
    pub updated: String,
    pub fields: Vec<Field>,
    pub tags: Vec<String>,
    pub preview: String,
}

impl From<core::ObjectSummary> for ObjectSummary {
    fn from(summary: core::ObjectSummary) -> Self {
        Self {
            id: summary.id,
            object_type: summary.object_type.into(),
            title: summary.title,
            path: summary.path,
            revision: summary.revision,
            created: summary.created,
            updated: summary.updated,
            fields: fields_from(summary.fields),
            tags: summary.tags,
            preview: summary.preview,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ObjectPage {
    pub items: Vec<ObjectSummary>,
    pub total: u64,
}

impl From<core::ObjectPage> for ObjectPage {
    fn from(page: core::ObjectPage) -> Self {
        Self {
            items: page.items.into_iter().map(Into::into).collect(),
            total: page.total,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FieldFilter {
    pub name: String,
    pub value: FieldValue,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ListQuery {
    pub object_type: Option<ObjectType>,
    pub direction: Option<String>,
    pub tag: Option<String>,
    pub status: Option<String>,
    pub stance: Option<String>,
    pub sort: SortKey,
    pub descending: bool,
    pub limit: u32,
    pub offset: u32,
    #[uniffi(default = [])]
    pub field_filters: Vec<FieldFilter>,
    #[uniffi(default = None)]
    pub sort_field: Option<String>,
}

impl From<ListQuery> for core::ListQuery {
    fn from(query: ListQuery) -> Self {
        Self {
            object_type: query.object_type,
            direction: query.direction,
            tag: query.tag,
            status: query.status,
            stance: query.stance,
            sort: query.sort.into(),
            descending: query.descending,
            limit: query.limit,
            offset: query.offset,
            field_filters: query
                .field_filters
                .into_iter()
                .map(|filter| core::FieldFilter {
                    name: filter.name,
                    value: filter.value.into(),
                })
                .collect(),
            sort_field: query.sort_field,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RelationView {
    pub relation_type: RelationType,
    pub target_id: String,
    pub target: Option<ObjectRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OutgoingLink {
    pub target: String,
    pub resolved: Option<ObjectRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Backlink {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct BoardRef {
    pub name: String,
    pub path: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ObjectDetail {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub revision: String,
    pub created: String,
    pub updated: String,
    pub tags: Vec<String>,
    pub fields: Vec<Field>,
    pub body: String,
    pub relations: Vec<RelationView>,
    pub links: Vec<OutgoingLink>,
    pub backlinks: Vec<Backlink>,
    pub boards: Vec<BoardRef>,
}

impl From<core::ObjectDetail> for ObjectDetail {
    fn from(detail: core::ObjectDetail) -> Self {
        Self {
            id: detail.id,
            object_type: detail.object_type.into(),
            title: detail.title,
            path: detail.path,
            revision: detail.revision,
            created: detail.created,
            updated: detail.updated,
            tags: detail.tags,
            fields: fields_from(detail.fields),
            body: detail.body,
            relations: detail
                .relations
                .into_iter()
                .map(|relation| RelationView {
                    relation_type: relation.relation_type.into(),
                    target_id: relation.target_id,
                    target: relation.target.map(Into::into),
                })
                .collect(),
            links: detail
                .links
                .into_iter()
                .map(|link| OutgoingLink {
                    target: link.target,
                    resolved: link.resolved.map(Into::into),
                })
                .collect(),
            backlinks: detail
                .backlinks
                .into_iter()
                .map(|backlink| Backlink {
                    id: backlink.id,
                    object_type: backlink.object_type.into(),
                    title: backlink.title,
                    kind: backlink.kind,
                })
                .collect(),
            boards: detail
                .boards
                .into_iter()
                .map(|board| BoardRef {
                    name: board.name,
                    path: board.path,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ObjectDraft {
    pub object_type: ObjectType,
    pub title: String,
    pub fields: Vec<Field>,
    pub tags: Vec<String>,
    pub body: String,
}

impl From<ObjectDraft> for core::ObjectDraft {
    fn from(draft: ObjectDraft) -> Self {
        Self {
            object_type: draft.object_type.into(),
            title: draft.title,
            fields: field_map_from(draft.fields),
            tags: draft.tags,
            body: draft.body,
            relations: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ObjectPatch {
    pub title: Option<String>,
    pub changed_fields: Vec<Field>,
    pub cleared_fields: Vec<String>,
    pub tags: Option<Vec<String>>,
    pub body: Option<String>,
}

impl From<ObjectPatch> for core::ObjectPatch {
    fn from(patch: ObjectPatch) -> Self {
        let changed = patch
            .changed_fields
            .into_iter()
            .map(|field| (field.name, Some(field.value.into())));
        let cleared = patch.cleared_fields.into_iter().map(|name| (name, None));
        Self {
            title: patch.title,
            fields: changed.chain(cleared).collect(),
            tags: patch.tags,
            body: patch.body,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImportOutcome {
    pub created: bool,
    pub object: ObjectDetail,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchHit {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub snippet: String,
}

impl From<core::SearchHit> for SearchHit {
    fn from(hit: core::SearchHit) -> Self {
        Self {
            id: hit.id,
            object_type: hit.object_type.into(),
            title: hit.title,
            path: hit.path,
            snippet: hit.snippet,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Suggestion {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub link_target: String,
}

impl From<core::Suggestion> for Suggestion {
    fn from(suggestion: core::Suggestion) -> Self {
        Self {
            id: suggestion.id,
            object_type: suggestion.object_type.into(),
            title: suggestion.title,
            link_target: suggestion.link_target,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TagCount {
    pub tag: String,
    pub count: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VaultCounts {
    pub papers: u64,
    pub concepts: u64,
    pub ideas: u64,
    pub directions: u64,
    pub boards: u64,
    pub trashed: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BoardSummary {
    pub name: String,
    pub path: String,
    pub revision: String,
    pub item_count: u64,
}

impl From<core::BoardSummary> for BoardSummary {
    fn from(board: core::BoardSummary) -> Self {
        Self {
            name: board.name,
            path: board.path,
            revision: board.revision,
            item_count: board.item_count,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ActivityAction {
    Created,
    Imported,
    Updated,
    Linked,
    Unlinked,
    Trashed,
    Restored,
    BoardCreated,
    BoardChanged,
    BoardRenamed,
    BoardTrashed,
}

mirror_enum!(
    ActivityAction,
    core::ActivityAction,
    [
        Created,
        Imported,
        Updated,
        Linked,
        Unlinked,
        Trashed,
        Restored,
        BoardCreated,
        BoardChanged,
        BoardRenamed,
        BoardTrashed
    ]
);

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ActivityEntry {
    pub id: String,
    pub time: String,
    pub actor: String,
    pub session: String,
    pub action: ActivityAction,
    pub subject: String,
    pub object_type: Option<ObjectType>,
    pub object_id: Option<String>,
    pub path: String,
    pub file_count: u32,
    pub undone: bool,
}

impl From<core::ActivityEntry> for ActivityEntry {
    fn from(entry: core::ActivityEntry) -> Self {
        Self {
            object_type: entry.object_type(),
            id: entry.id,
            time: entry.time,
            actor: entry.actor,
            session: entry.session,
            action: entry.action.into(),
            subject: entry.subject,
            object_id: entry.object_id,
            path: entry.path,
            file_count: entry.file_count,
            undone: entry.undone,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UndoSummary {
    pub undone: u32,
    pub skipped: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BibtexFailure {
    pub key: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BibtexImport {
    pub created: Vec<ObjectSummary>,
    pub existing: Vec<ObjectSummary>,
    pub failed: Vec<BibtexFailure>,
}

impl From<core::BibtexImport> for BibtexImport {
    fn from(import: core::BibtexImport) -> Self {
        Self {
            created: import.created.into_iter().map(Into::into).collect(),
            existing: import.existing.into_iter().map(Into::into).collect(),
            failed: import
                .failed
                .into_iter()
                .map(|failure| BibtexFailure {
                    key: failure.key,
                    message: failure.message,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TrashEntry {
    pub trash_path: String,
    pub is_board: bool,
    pub title: String,
    pub id: Option<String>,
    pub object_type: Option<ObjectType>,
}

impl From<core::TrashEntry> for TrashEntry {
    fn from(entry: core::TrashEntry) -> Self {
        Self {
            is_board: entry.object_type.is_none(),
            trash_path: entry.trash_path,
            title: entry.title,
            id: entry.id,
            object_type: entry.object_type.map(Into::into),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum VaultChange {
    ObjectChanged { id: String },
    ObjectRemoved { id: String },
    BoardChanged { path: String },
    BoardRemoved { path: String },
    TrashChanged,
    IndexRebuilt,
    ActivityChanged,
    SpaceChanged,
}

impl From<core::VaultChange> for VaultChange {
    fn from(change: core::VaultChange) -> Self {
        match change {
            core::VaultChange::ObjectChanged { id } => VaultChange::ObjectChanged { id },
            core::VaultChange::ObjectRemoved { id } => VaultChange::ObjectRemoved { id },
            core::VaultChange::BoardChanged { path } => VaultChange::BoardChanged { path },
            core::VaultChange::BoardRemoved { path } => VaultChange::BoardRemoved { path },
            core::VaultChange::TrashChanged => VaultChange::TrashChanged,
            core::VaultChange::IndexRebuilt => VaultChange::IndexRebuilt,
            core::VaultChange::ActivityChanged => VaultChange::ActivityChanged,
            core::VaultChange::SpaceChanged => VaultChange::SpaceChanged,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct GraphNode {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub degree: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct GraphEdge {
    pub source: String,
    pub target: String,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GraphData {
    pub nodes: Vec<GraphNode>,
    pub edges: Vec<GraphEdge>,
    pub total_nodes: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct Space {
    pub name: String,
    pub path: String,
    pub is_current: bool,
    pub is_available: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DiffLine {
    pub kind: DiffKind,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ConnectionPlan {
    pub client: AgentClient,
    pub config_path: String,
    pub config_existed: bool,
    pub before: String,
    pub after: String,
    pub diff: Vec<DiffLine>,
    pub changes_anything: bool,
}

impl From<agents::ConnectionPlan> for ConnectionPlan {
    fn from(plan: agents::ConnectionPlan) -> Self {
        Self {
            changes_anything: plan.changes_anything(),
            client: plan.client.into(),
            config_path: plan.config_path.display().to_string(),
            config_existed: plan.config_existed,
            before: plan.before,
            after: plan.after,
            diff: plan
                .diff
                .into_iter()
                .map(|line| DiffLine {
                    kind: line.kind.into(),
                    text: line.text,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AgentStatus {
    pub client: AgentClient,
    pub name: String,
    pub state: ConnectionState,
    pub config_path: String,
}
