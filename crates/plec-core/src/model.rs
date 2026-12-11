use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt;
use std::hash::{Hash, Hasher};

use serde::{Deserialize, Deserializer, Serialize, Serializer};

use crate::error::{PlecError, PlecResult};

pub const LONGEST_IDENTIFIER: usize = 64;

pub fn is_identifier(text: &str) -> bool {
    let mut characters = text.chars();
    text.len() <= LONGEST_IDENTIFIER
        && characters
            .next()
            .is_some_and(|first| first.is_ascii_lowercase())
        && characters.all(|character| {
            character.is_ascii_lowercase() || character.is_ascii_digit() || character == '_'
        })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BuiltinKind {
    Paper,
    Concept,
    Idea,
    Direction,
}

impl BuiltinKind {
    pub const ALL: [BuiltinKind; 4] = [
        BuiltinKind::Paper,
        BuiltinKind::Concept,
        BuiltinKind::Idea,
        BuiltinKind::Direction,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            BuiltinKind::Paper => "paper",
            BuiltinKind::Concept => "concept",
            BuiltinKind::Idea => "idea",
            BuiltinKind::Direction => "direction",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL.into_iter().find(|kind| kind.as_str() == wanted)
    }

    pub fn object_type(self) -> ObjectType {
        ObjectType(Cow::Borrowed(self.as_str()))
    }

    pub fn folder(self) -> &'static str {
        match self {
            BuiltinKind::Paper => "Papers",
            BuiltinKind::Concept => "Concepts",
            BuiltinKind::Idea => "Ideas",
            BuiltinKind::Direction => "Directions",
        }
    }
}

#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct ObjectType(Cow<'static, str>);

impl ObjectType {
    pub const PAPER: ObjectType = ObjectType(Cow::Borrowed("paper"));
    pub const CONCEPT: ObjectType = ObjectType(Cow::Borrowed("concept"));
    pub const IDEA: ObjectType = ObjectType(Cow::Borrowed("idea"));
    pub const DIRECTION: ObjectType = ObjectType(Cow::Borrowed("direction"));
    pub const BUILTIN: [ObjectType; 4] = [Self::PAPER, Self::CONCEPT, Self::IDEA, Self::DIRECTION];

    pub fn new(id: &str) -> PlecResult<Self> {
        Self::parse(id).ok_or_else(|| {
            PlecError::invalid(format!(
                "'{}' is not a type id, use lowercase letters, digits and underscores, starting with a letter",
                id.trim()
            ))
        })
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        if let Some(kind) = BuiltinKind::parse(&wanted) {
            return Some(kind.object_type());
        }
        is_identifier(&wanted).then_some(ObjectType(Cow::Owned(wanted)))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn builtin(&self) -> Option<BuiltinKind> {
        BuiltinKind::parse(self.as_str())
    }

    pub fn is(&self, kind: BuiltinKind) -> bool {
        self.as_str() == kind.as_str()
    }
}

impl Hash for ObjectType {
    fn hash<H: Hasher>(&self, state: &mut H) {
        self.as_str().hash(state);
    }
}

impl fmt::Debug for ObjectType {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "ObjectType({:?})", self.as_str())
    }
}

impl fmt::Display for ObjectType {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

impl From<BuiltinKind> for ObjectType {
    fn from(kind: BuiltinKind) -> Self {
        kind.object_type()
    }
}

impl Serialize for ObjectType {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for ObjectType {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let text = String::deserialize(deserializer)?;
        ObjectType::new(&text).map_err(serde::de::Error::custom)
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

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(untagged)]
pub enum FieldValue {
    Text(String),
    Integer(i64),
    List(Vec<String>),
    Bool(bool),
    Number(f64),
    Date(String),
}

impl PartialEq for FieldValue {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (FieldValue::Text(first), FieldValue::Text(second))
            | (FieldValue::Date(first), FieldValue::Date(second)) => first == second,
            (FieldValue::Integer(first), FieldValue::Integer(second)) => first == second,
            (FieldValue::List(first), FieldValue::List(second)) => first == second,
            (FieldValue::Bool(first), FieldValue::Bool(second)) => first == second,
            (FieldValue::Number(first), FieldValue::Number(second)) => {
                first.to_bits() == second.to_bits()
            }
            _ => false,
        }
    }
}

impl Eq for FieldValue {}

impl Hash for FieldValue {
    fn hash<H: Hasher>(&self, state: &mut H) {
        std::mem::discriminant(self).hash(state);
        match self {
            FieldValue::Text(text) | FieldValue::Date(text) => text.hash(state),
            FieldValue::Integer(number) => number.hash(state),
            FieldValue::List(items) => items.hash(state),
            FieldValue::Bool(flag) => flag.hash(state),
            FieldValue::Number(number) => number.to_bits().hash(state),
        }
    }
}

pub fn number_text(number: f64) -> String {
    if number.fract() == 0.0 && number.abs() < 1e15 {
        format!("{}", number as i64)
    } else {
        number.to_string()
    }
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

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            FieldValue::Bool(flag) => Some(*flag),
            _ => None,
        }
    }

    pub fn as_number(&self) -> Option<f64> {
        match self {
            FieldValue::Number(number) => Some(*number),
            FieldValue::Integer(number) => Some(*number as f64),
            _ => None,
        }
    }

    pub fn as_date(&self) -> Option<&str> {
        match self {
            FieldValue::Date(date) => Some(date),
            _ => None,
        }
    }

    pub fn searchable_text(&self) -> String {
        match self {
            FieldValue::Text(text) | FieldValue::Date(text) => text.clone(),
            FieldValue::Integer(number) => number.to_string(),
            FieldValue::List(items) => items.join(", "),
            FieldValue::Bool(flag) => flag.to_string(),
            FieldValue::Number(number) => number_text(*number),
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn type_ids_are_lowercase_slugs() {
        assert_eq!(ObjectType::parse(" Paper "), Some(ObjectType::PAPER));
        assert_eq!(
            ObjectType::parse("task").map(|id| id.as_str().to_owned()),
            Some("task".to_owned())
        );
        assert_eq!(
            ObjectType::parse("Due_Date2").map(|id| id.to_string()),
            Some("due_date2".to_owned())
        );
        for invalid in ["", "2fast", "with space", "dash-ed", "задача", "_lead"] {
            assert_eq!(ObjectType::parse(invalid), None, "{invalid}");
        }
        assert!(ObjectType::new("bad id").is_err());
        assert_eq!(ObjectType::parse(&"a".repeat(65)), None);
    }

    #[test]
    fn built_in_types_know_their_kind() {
        assert_eq!(ObjectType::IDEA.builtin(), Some(BuiltinKind::Idea));
        assert!(ObjectType::DIRECTION.is(BuiltinKind::Direction));
        let task = ObjectType::new("task").expect("task");
        assert_eq!(task.builtin(), None);
        assert_eq!(BuiltinKind::Concept.object_type(), ObjectType::CONCEPT);
        assert_eq!(ObjectType::BUILTIN.len(), 4);
    }

    #[test]
    fn type_ids_serialize_as_plain_strings() {
        let task = ObjectType::new("task").expect("task");
        assert_eq!(serde_json::to_string(&task).expect("json"), "\"task\"");
        let parsed: ObjectType = serde_json::from_str("\"paper\"").expect("parse");
        assert_eq!(parsed, ObjectType::PAPER);
        assert!(serde_json::from_str::<ObjectType>("\"not valid\"").is_err());
    }

    #[test]
    fn numbers_compare_by_value_and_render_without_a_trailing_zero() {
        assert_eq!(FieldValue::Number(2.5), FieldValue::Number(2.5));
        assert_ne!(FieldValue::Number(2.5), FieldValue::Text("2.5".into()));
        assert_eq!(number_text(3.0), "3");
        assert_eq!(number_text(-0.25), "-0.25");
        assert_eq!(FieldValue::Bool(true).searchable_text(), "true");
        assert_eq!(FieldValue::Integer(4).as_number(), Some(4.0));
    }
}
