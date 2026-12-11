use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::index::{Backlink, BoardRef, ObjectSummary, OutgoingLink};
use crate::model::{FieldMap, FieldValue, ObjectRef, ObjectType, Relation, RelationType};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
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

pub trait VaultObserver: Send + Sync {
    fn vault_changed(&self, changes: &[VaultChange]);
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct ObjectDraft {
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    #[serde(default)]
    pub fields: FieldMap,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub body: String,
    #[serde(default)]
    pub relations: Vec<Relation>,
}

impl ObjectDraft {
    pub fn titled(object_type: ObjectType, title: impl Into<String>) -> Self {
        Self {
            object_type,
            title: title.into(),
            fields: FieldMap::new(),
            tags: Vec::new(),
            body: String::new(),
            relations: Vec::new(),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
pub struct ObjectPatch {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub fields: BTreeMap<String, Option<FieldValue>>,
    #[serde(default)]
    pub tags: Option<Vec<String>>,
    #[serde(default)]
    pub body: Option<String>,
}

impl ObjectPatch {
    pub fn is_empty(&self) -> bool {
        self.title.is_none() && self.fields.is_empty() && self.tags.is_none() && self.body.is_none()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct RelationView {
    #[serde(rename = "type")]
    pub relation_type: RelationType,
    pub target_id: String,
    pub target: Option<ObjectRef>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ObjectDetail {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub revision: String,
    pub created: String,
    pub updated: String,
    pub tags: Vec<String>,
    pub fields: FieldMap,
    pub body: String,
    pub relations: Vec<RelationView>,
    pub links: Vec<OutgoingLink>,
    pub backlinks: Vec<Backlink>,
    pub boards: Vec<BoardRef>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ImportOutcome {
    pub created: bool,
    pub object: ObjectDetail,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct BibtexFailure {
    pub key: String,
    pub message: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct BibtexImport {
    pub created: Vec<ObjectSummary>,
    pub existing: Vec<ObjectSummary>,
    pub failed: Vec<BibtexFailure>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct TrashEntry {
    pub trash_path: String,
    pub kind: String,
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    pub object_type: Option<ObjectType>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SectionView {
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stage: Option<String>,
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ItemView {
    pub id: String,
    pub kind: String,
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub section: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub object: Option<ObjectRef>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub missing: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct EdgeView {
    pub id: String,
    pub from: String,
    pub to: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct BoardView {
    pub name: String,
    pub path: String,
    pub revision: String,
    pub sections: Vec<SectionView>,
    pub items: Vec<ItemView>,
    pub edges: Vec<EdgeView>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct BoardItemDraft {
    #[serde(default)]
    pub object_id: Option<String>,
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub section: Option<String>,
    #[serde(default)]
    pub x: Option<i64>,
    #[serde(default)]
    pub y: Option<i64>,
    #[serde(default)]
    pub width: Option<i64>,
    #[serde(default)]
    pub height: Option<i64>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct BoardMove {
    pub id: String,
    #[serde(default)]
    pub x: Option<i64>,
    #[serde(default)]
    pub y: Option<i64>,
    #[serde(default)]
    pub width: Option<i64>,
    #[serde(default)]
    pub height: Option<i64>,
}
