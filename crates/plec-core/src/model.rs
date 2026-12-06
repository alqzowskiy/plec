use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ObjectType {
    Paper,
    Concept,
    Idea,
    Direction,
}

impl ObjectType {
    pub const ALL: [ObjectType; 4] = [
        ObjectType::Paper,
        ObjectType::Concept,
        ObjectType::Idea,
        ObjectType::Direction,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            ObjectType::Paper => "paper",
            ObjectType::Concept => "concept",
            ObjectType::Idea => "idea",
            ObjectType::Direction => "direction",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL
            .into_iter()
            .find(|object_type| object_type.as_str() == wanted)
    }

    pub fn folder(self) -> &'static str {
        match self {
            ObjectType::Paper => "Papers",
            ObjectType::Concept => "Concepts",
            ObjectType::Idea => "Ideas",
            ObjectType::Direction => "Directions",
        }
    }

    pub fn from_folder(folder: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|object_type| object_type.folder().eq_ignore_ascii_case(folder))
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RelationType {
    RelatesTo,
    Supports,
    Contradicts,
    BuildsOn,
    PartOf,
}

impl RelationType {
    pub const ALL: [RelationType; 5] = [
        RelationType::RelatesTo,
        RelationType::Supports,
        RelationType::Contradicts,
        RelationType::BuildsOn,
        RelationType::PartOf,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            RelationType::RelatesTo => "relates_to",
            RelationType::Supports => "supports",
            RelationType::Contradicts => "contradicts",
            RelationType::BuildsOn => "builds_on",
            RelationType::PartOf => "part_of",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL
            .into_iter()
            .find(|relation_type| relation_type.as_str() == wanted)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Relation {
    #[serde(rename = "type")]
    pub relation_type: RelationType,
    pub target_id: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum FieldValue {
    Text(String),
    Integer(i64),
    List(Vec<String>),
}

impl FieldValue {
    pub fn as_text(&self) -> Option<&str> {
        match self {
            FieldValue::Text(text) => Some(text),
            _ => None,
        }
    }

    pub fn as_integer(&self) -> Option<i64> {
        match self {
            FieldValue::Integer(number) => Some(*number),
            _ => None,
        }
    }

    pub fn as_list(&self) -> Option<&[String]> {
        match self {
            FieldValue::List(items) => Some(items),
            _ => None,
        }
    }

    pub fn searchable_text(&self) -> String {
        match self {
            FieldValue::Text(text) => text.clone(),
            FieldValue::Integer(number) => number.to_string(),
            FieldValue::List(items) => items.join(", "),
        }
    }
}

pub type FieldMap = BTreeMap<String, FieldValue>;

#[derive(Clone, Debug, PartialEq)]
pub struct ObjectDocument {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub tags: Vec<String>,
    pub created: String,
    pub updated: String,
    pub relations: Vec<Relation>,
    pub fields: FieldMap,
    pub extra: serde_yaml::Mapping,
    pub body: String,
}

impl ObjectDocument {
    pub fn text_field(&self, name: &str) -> Option<&str> {
        self.fields.get(name).and_then(FieldValue::as_text)
    }

    pub fn list_field(&self, name: &str) -> &[String] {
        self.fields
            .get(name)
            .and_then(FieldValue::as_list)
            .unwrap_or(&[])
    }

    pub fn integer_field(&self, name: &str) -> Option<i64> {
        self.fields.get(name).and_then(FieldValue::as_integer)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObjectRef {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
}
