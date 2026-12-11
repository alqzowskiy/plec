use std::borrow::Cow;

use plec_core::{RelationType, SortKey};
use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::Deserialize;
use serde_json::{Map, Value};

pub const TYPE_ID_MARKER: &str = "x-plec-type-id";
pub const FIELDS_MARKER: &str = "x-plec-fields";

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(transparent)]
pub struct TypeId(pub String);

impl JsonSchema for TypeId {
    fn inline_schema() -> bool {
        true
    }

    fn schema_name() -> Cow<'static, str> {
        Cow::Borrowed("TypeId")
    }

    fn json_schema(_generator: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "x-plec-type-id": true,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
#[schemars(inline)]
pub enum RelationKind {
    RelatesTo,
    Supports,
    Contradicts,
    BuildsOn,
    PartOf,
}

impl From<RelationKind> for RelationType {
    fn from(kind: RelationKind) -> Self {
        match kind {
            RelationKind::RelatesTo => RelationType::RelatesTo,
            RelationKind::Supports => RelationType::Supports,
            RelationKind::Contradicts => RelationType::Contradicts,
            RelationKind::BuildsOn => RelationType::BuildsOn,
            RelationKind::PartOf => RelationType::PartOf,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
#[schemars(inline)]
pub enum SortField {
    Title,
    Year,
    Created,
    Updated,
    Status,
    Stance,
    Directions,
}

impl From<SortField> for SortKey {
    fn from(field: SortField) -> Self {
        match field {
            SortField::Title => SortKey::Title,
            SortField::Year => SortKey::Year,
            SortField::Created => SortKey::Created,
            SortField::Updated => SortKey::Updated,
            SortField::Status => SortKey::Status,
            SortField::Stance => SortKey::Stance,
            SortField::Directions => SortKey::Directions,
        }
    }
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct SearchParameters {
    #[schemars(
        description = "Words to look for in titles, bodies, fields and tags. Prefixes match."
    )]
    pub query: String,
    #[serde(default)]
    #[schemars(description = "Restrict results to these object types. Omit to search everything.")]
    pub types: Vec<TypeId>,
    #[serde(default)]
    #[schemars(description = "Maximum number of results, 1 to 100. Defaults to 20.")]
    pub limit: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ListObjectsParameters {
    #[serde(default, rename = "type")]
    #[schemars(description = "Only objects of this type.")]
    pub object_type: Option<TypeId>,
    #[serde(default)]
    #[schemars(description = "Only objects filed under this direction, given as its title or id.")]
    pub direction: Option<String>,
    #[serde(default)]
    #[schemars(description = "Only objects carrying this tag.")]
    pub tag: Option<String>,
    #[serde(default)]
    #[schemars(
        description = "Only objects with this status. Papers: to_read, reading, read. Ideas: raw, developing, tested, dropped."
    )]
    pub status: Option<String>,
    #[serde(default)]
    #[schemars(
        description = "Only papers with this stance: supports, contradicts, neutral or unknown."
    )]
    pub stance: Option<String>,
    #[serde(default)]
    #[schemars(description = "Field to sort by. Defaults to title.")]
    pub sort: Option<SortField>,
    #[serde(default)]
    #[schemars(
        description = "Sort by this field of the type instead, for example due. Overrides sort. Objects without a value come last."
    )]
    pub sort_field: Option<String>,
    #[serde(default)]
    #[schemars(
        description = "Only objects whose fields have these values, for example {\"status\": \"todo\", \"done\": false}. A list matches objects that carry every listed item."
    )]
    pub filters: Map<String, Value>,
    #[serde(default)]
    #[schemars(description = "Sort from largest to smallest. Defaults to false.")]
    pub descending: bool,
    #[serde(default)]
    #[schemars(description = "Page size, 1 to 100. Defaults to 50.")]
    pub limit: Option<u32>,
    #[serde(default)]
    #[schemars(description = "Number of objects to skip. Defaults to 0.")]
    pub offset: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ObjectIdParameters {
    #[schemars(description = "Object id as returned by search, list_objects or create_object.")]
    pub id: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct NewObject {
    #[serde(rename = "type")]
    #[schemars(description = "Type of the new object.")]
    pub object_type: TypeId,
    #[schemars(description = "Title. It also becomes the file name.")]
    pub title: String,
    #[serde(default)]
    #[schemars(
        description = "Type-specific fields. paper: authors (list), year (integer), venue, url, arxiv_id, abstract, pdf, directions (list of direction titles), method, metric, stance, status. concept: aliases (list), directions (list). idea: status, directions (list), pipeline_stage (optional, only for the Pipeline board). direction: description (older files only; write what a direction covers in the body instead).",
        extend("x-plec-fields" = true)
    )]
    pub fields: Map<String, Value>,
    #[serde(default)]
    #[schemars(description = "Tags without the leading #.")]
    pub tags: Vec<String>,
    #[serde(default)]
    #[schemars(
        description = "Markdown body. Leave it out for concepts and ideas unless the user explicitly asked you to write it."
    )]
    pub body: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct CreateObjectParameters {
    #[schemars(description = "One to twenty objects to create in order.")]
    pub objects: Vec<NewObject>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ImportDoiParameters {
    #[schemars(
        description = "DOI or DOI link, for example 10.1145/3635636.3656204 or https://doi.org/10.1145/3635636.3656204."
    )]
    pub reference: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ImportBibtexParameters {
    #[schemars(description = "BibTeX text with one or more entries.")]
    pub bibtex: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ExportBibtexParameters {
    #[schemars(description = "Ids of the papers to export. Leave out to export every paper.")]
    pub ids: Option<Vec<String>>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ImportArxivParameters {
    #[schemars(
        description = "arXiv link or identifier, for example https://arxiv.org/abs/1706.03762, arxiv.org/pdf/1706.03762 or 1706.03762."
    )]
    pub reference: String,
    #[serde(default)]
    #[schemars(
        description = "Also download the PDF from arXiv into Attachments and set the paper's pdf field. Off by default. Turn it on only for papers someone will read, since every PDF is a separate download from arXiv. A failed download does not undo the import; the reason is returned in pdf_error."
    )]
    pub download_pdf: bool,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct UpdateObjectParameters {
    #[schemars(description = "Id of the object to change.")]
    pub id: String,
    #[schemars(
        description = "Revision from your latest read of this object. The update is rejected with revision_conflict if the file changed since then."
    )]
    pub expected_revision: String,
    #[serde(default)]
    #[schemars(description = "New title. The file is renamed and links to it are rewritten.")]
    pub title: Option<String>,
    #[serde(default)]
    #[schemars(
        description = "Fields to change. Only the listed keys are touched. A key set to null clears that field. See create_object for the field names of each type."
    )]
    pub fields: Map<String, Value>,
    #[serde(default)]
    #[schemars(description = "Replaces the whole tag list when given.")]
    pub tags: Option<Vec<String>>,
    #[serde(default)]
    #[schemars(
        description = "Replaces the whole Markdown body when given. Do not send it for concepts and ideas unless the user explicitly asked you to write their text."
    )]
    pub body: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct LinkObjectsParameters {
    #[schemars(description = "Id of the object that will carry the relation.")]
    pub source_id: String,
    #[schemars(description = "Id of the object the relation points to.")]
    pub target_id: String,
    #[schemars(description = "Meaning of the relation, read as: source <relation> target.")]
    pub relation: RelationKind,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct UnlinkObjectsParameters {
    #[schemars(description = "Id of the object that carries the relation.")]
    pub source_id: String,
    #[schemars(description = "Id of the object the relation points to.")]
    pub target_id: String,
    #[serde(default)]
    #[schemars(
        description = "Remove only this kind of relation. Omit to remove every relation between the two."
    )]
    pub relation: Option<RelationKind>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct SwitchSpaceParameters {
    #[schemars(description = "Name of the space as shown by list_spaces, or its folder path.")]
    pub space: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PageParameters {
    #[serde(default)]
    #[schemars(description = "Page size, 1 to 100. Defaults to 100.")]
    pub limit: Option<u32>,
    #[serde(default)]
    #[schemars(description = "Number of entries to skip. Defaults to 0.")]
    pub offset: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct GetBoardParameters {
    #[schemars(
        description = "Board name such as Pipeline, or its path such as Boards/Pipeline.canvas."
    )]
    pub board: String,
    #[serde(default)]
    #[schemars(
        description = "Maximum number of items and of edges to return, 1 to 100. Defaults to 100."
    )]
    pub limit: Option<u32>,
    #[serde(default)]
    #[schemars(description = "Number of items and of edges to skip. Defaults to 0.")]
    pub offset: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct CreateBoardParameters {
    #[schemars(description = "Name of the new board. It becomes the file name.")]
    pub name: String,
    #[serde(default)]
    #[schemars(description = "Labels of sections to lay out from left to right.")]
    pub sections: Vec<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct AddToBoardParameters {
    #[schemars(description = "Board name or path.")]
    pub board: String,
    #[serde(default)]
    #[schemars(
        description = "Id of the object to show as a card. Pass either object_id or text. Adding an object that is already on the board moves its card instead of duplicating it."
    )]
    pub object_id: Option<String>,
    #[serde(default)]
    #[schemars(description = "Text of a free note card. Pass either object_id or text.")]
    pub text: Option<String>,
    #[serde(default)]
    #[schemars(
        description = "Section to put the card into, by label, id or pipeline stage key. The server finds a free spot inside it."
    )]
    pub section: Option<String>,
    #[serde(default)]
    #[schemars(description = "Exact left coordinate. Needs y as well and overrides section.")]
    pub x: Option<i64>,
    #[serde(default)]
    #[schemars(description = "Exact top coordinate. Needs x as well and overrides section.")]
    pub y: Option<i64>,
    #[serde(default)]
    #[schemars(description = "Card width. Defaults to a standard card size.")]
    pub width: Option<i64>,
    #[serde(default)]
    #[schemars(description = "Card height. Defaults to a standard card size.")]
    pub height: Option<i64>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ConnectOnBoardParameters {
    #[schemars(description = "Board name or path.")]
    pub board: String,
    #[schemars(
        description = "Where the arrow starts: a board item id, an object id or a section label."
    )]
    pub from: String,
    #[schemars(
        description = "Where the arrow points: a board item id, an object id or a section label."
    )]
    pub to: String,
    #[serde(default)]
    #[schemars(description = "Optional text shown on the arrow.")]
    pub label: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ItemMove {
    #[schemars(description = "Board item id, object id or section label.")]
    pub id: String,
    #[serde(default)]
    #[schemars(description = "New left coordinate.")]
    pub x: Option<i64>,
    #[serde(default)]
    #[schemars(description = "New top coordinate.")]
    pub y: Option<i64>,
    #[serde(default)]
    #[schemars(description = "New width.")]
    pub width: Option<i64>,
    #[serde(default)]
    #[schemars(description = "New height.")]
    pub height: Option<i64>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct MoveBoardItemsParameters {
    #[schemars(description = "Board name or path.")]
    pub board: String,
    #[schemars(
        description = "One to a hundred moves. Moving a section carries the cards inside it."
    )]
    pub moves: Vec<ItemMove>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ProjectBriefParameters {
    #[serde(default)]
    #[schemars(
        description = "Size of the brief in tokens, counted as four characters each. 200 to 20000, defaults to 2000."
    )]
    pub max_tokens: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct RecallParameters {
    #[schemars(
        description = "What you are about to work on, for example a module, a feature or a term. Words are matched in titles, bodies, fields and tags."
    )]
    pub topic: String,
    #[serde(default)]
    #[schemars(description = "Maximum number of notes, 1 to 20. Defaults to 5.")]
    pub limit: Option<u32>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct RecordSessionParameters {
    #[schemars(
        description = "What this session did and learned, in a few sentences. It is appended to the Session log note under the current date and time."
    )]
    pub summary: String,
    #[serde(default)]
    #[schemars(
        description = "Ids or titles of the notes this session created or changed. The entry lists them as [[links]]."
    )]
    pub notes: Vec<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct RemoveFromBoardParameters {
    #[schemars(description = "Board name or path.")]
    pub board: String,
    #[schemars(
        description = "Ids of board items or arrows to take off the board. Object ids work too. The objects themselves are kept."
    )]
    pub items: Vec<String>,
}
