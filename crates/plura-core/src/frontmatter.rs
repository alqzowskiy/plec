use serde_yaml::{Mapping, Value};

use crate::clock::now_timestamp;
use crate::error::{PluraError, PluraResult};
use crate::model::{FieldMap, FieldValue, ObjectDocument, ObjectType, Relation, RelationType};
use crate::schema::{
    FieldKind, FieldSpec, apply_default_choices, clean_list, field_specs, normalize_field,
};

const FENCE: &str = "---";
const DOCUMENT_END: &str = "...";

#[derive(Clone, Debug, PartialEq)]
pub struct RawDocument {
    pub frontmatter: Option<Mapping>,
    pub body: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ParsedObject {
    pub document: ObjectDocument,
    pub has_id: bool,
    pub has_timestamps: bool,
    pub complete: bool,
}

pub fn split_document(text: &str) -> PluraResult<RawDocument> {
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let Some(after_open) = strip_opening_fence(text) else {
        return Ok(RawDocument {
            frontmatter: None,
            body: normalize_body(text),
        });
    };
    let mut offset = 0usize;
    for line in after_open.split_inclusive('\n') {
        let content = line.trim_end_matches(['\n', '\r']);
        if content == FENCE || content == DOCUMENT_END {
            let yaml = &after_open[..offset];
            let body = &after_open[offset + line.len()..];
            return Ok(RawDocument {
                frontmatter: Some(parse_mapping(yaml)?),
                body: normalize_body(body),
            });
        }
        offset += line.len();
    }
    Ok(RawDocument {
        frontmatter: None,
        body: normalize_body(text),
    })
}

fn strip_opening_fence(text: &str) -> Option<&str> {
    let rest = text.strip_prefix(FENCE)?;
    rest.strip_prefix("\r\n")
        .or_else(|| rest.strip_prefix('\n'))
}

fn parse_mapping(yaml: &str) -> PluraResult<Mapping> {
    if yaml.trim().is_empty() {
        return Ok(Mapping::new());
    }
    match serde_yaml::from_str::<Value>(yaml)? {
        Value::Mapping(mapping) => Ok(mapping),
        Value::Null => Ok(Mapping::new()),
        _ => Err(PluraError::Parse(
            "frontmatter must be a YAML mapping".to_owned(),
        )),
    }
}

fn normalize_body(body: &str) -> String {
    body.trim_start_matches(['\n', '\r']).to_owned()
}

pub fn join_document(frontmatter: &Mapping, body: &str) -> PluraResult<String> {
    let yaml = serde_yaml::to_string(frontmatter)?;
    let mut text = String::with_capacity(yaml.len() + body.len() + 16);
    text.push_str(FENCE);
    text.push('\n');
    text.push_str(&yaml);
    if !yaml.ends_with('\n') {
        text.push('\n');
    }
    text.push_str(FENCE);
    text.push('\n');
    let body = normalize_body(body);
    if !body.is_empty() {
        text.push('\n');
        text.push_str(&body);
        if !body.ends_with('\n') {
            text.push('\n');
        }
    }
    Ok(text)
}

pub fn parse_object(
    text: &str,
    fallback_type: ObjectType,
    fallback_title: &str,
) -> PluraResult<ParsedObject> {
    let raw = split_document(text)?;
    let mut mapping = raw.frontmatter.unwrap_or_default();
    let mut complete = true;

    let id = take_text(&mut mapping, "id").filter(|id| !id.trim().is_empty());
    let has_id = id.is_some();
    complete &= has_id;
    let id = id.map_or_else(new_object_id, |id| id.trim().to_owned());

    let declared_type = take_text(&mut mapping, "type").and_then(|text| ObjectType::parse(&text));
    complete &= declared_type.is_some();
    let object_type = declared_type.unwrap_or(fallback_type);

    let title = take_text(&mut mapping, "title")
        .map(|title| title.trim().to_owned())
        .filter(|title| !title.is_empty());
    complete &= title.is_some();
    let title = title.unwrap_or_else(|| fallback_title.to_owned());

    let fields = take_fields(&mut mapping, object_type);
    let tags = mapping
        .shift_remove("tags")
        .map(|value| clean_tags(text_list(&value)))
        .unwrap_or_default();
    let relations = mapping
        .shift_remove("relations")
        .map(|value| parse_relations(&value))
        .unwrap_or_default();

    let created = take_text(&mut mapping, "created");
    let updated = take_text(&mut mapping, "updated");
    let has_timestamps = created.is_some() && updated.is_some();
    complete &= has_timestamps;
    let now = now_timestamp();
    let created = created.unwrap_or_else(|| now.clone());
    let updated = updated.unwrap_or(now);

    Ok(ParsedObject {
        document: ObjectDocument {
            id,
            object_type,
            title,
            tags,
            created,
            updated,
            relations,
            fields,
            extra: mapping,
            body: raw.body,
        },
        has_id,
        has_timestamps,
        complete,
    })
}

pub fn new_object_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

fn take_text(mapping: &mut Mapping, key: &str) -> Option<String> {
    mapping
        .shift_remove(key)
        .and_then(|value| scalar_text(&value))
}

fn scalar_text(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Number(number) => Some(number.to_string()),
        Value::Bool(flag) => Some(flag.to_string()),
        _ => None,
    }
}

fn text_list(value: &Value) -> Vec<String> {
    match value {
        Value::Sequence(items) => items.iter().filter_map(scalar_text).collect(),
        other => scalar_text(other).into_iter().collect(),
    }
}

fn clean_tags(raw: Vec<String>) -> Vec<String> {
    let split = raw
        .iter()
        .flat_map(|item| item.split(','))
        .map(|tag| tag.trim().trim_start_matches('#').to_owned())
        .collect();
    clean_list(split)
}

fn parse_relations(value: &Value) -> Vec<Relation> {
    let Value::Sequence(items) = value else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| {
            let entry = item.as_mapping()?;
            let relation_type = entry
                .get("type")
                .and_then(scalar_text)
                .and_then(|text| RelationType::parse(&text))?;
            let target_id = entry.get("target_id").and_then(scalar_text)?;
            Some(Relation {
                relation_type,
                target_id: target_id.trim().to_owned(),
            })
        })
        .filter(|relation| !relation.target_id.is_empty())
        .collect()
}

fn take_fields(mapping: &mut Mapping, object_type: ObjectType) -> FieldMap {
    let mut fields = FieldMap::new();
    for spec in field_specs(object_type) {
        let Some(value) = mapping.shift_remove(spec.name) else {
            continue;
        };
        let normalized = lenient_field_value(spec, &value)
            .and_then(|value| normalize_field(object_type, spec.name, value).ok())
            .flatten();
        if let Some(value) = normalized {
            fields.insert(spec.name.to_owned(), value);
        }
    }
    apply_default_choices(object_type, &mut fields);
    fields
}

fn lenient_field_value(spec: &FieldSpec, value: &Value) -> Option<FieldValue> {
    match spec.kind {
        FieldKind::List => Some(FieldValue::List(text_list(value))),
        FieldKind::Integer => match value {
            Value::Number(number) => number
                .as_i64()
                .or_else(|| number.as_f64().map(|float| float.round() as i64))
                .map(FieldValue::Integer),
            other => scalar_text(other).map(FieldValue::Text),
        },
        FieldKind::Text | FieldKind::LongText | FieldKind::Choice => match value {
            Value::Sequence(_) => Some(FieldValue::Text(text_list(value).join(", "))),
            other => scalar_text(other).map(FieldValue::Text),
        },
    }
}

pub fn render_object(document: &ObjectDocument) -> PluraResult<String> {
    let mut mapping = Mapping::new();
    insert_text(&mut mapping, "id", &document.id);
    insert_text(&mut mapping, "type", document.object_type.as_str());
    insert_text(&mut mapping, "title", &document.title);
    for spec in field_specs(document.object_type) {
        if let Some(value) = document.fields.get(spec.name) {
            mapping.insert(Value::from(spec.name), field_to_yaml(value));
        }
    }
    if !document.tags.is_empty() {
        mapping.insert(Value::from("tags"), strings_to_yaml(&document.tags));
    }
    if !document.relations.is_empty() {
        mapping.insert(
            Value::from("relations"),
            relations_to_yaml(&document.relations),
        );
    }
    insert_text(&mut mapping, "created", &document.created);
    insert_text(&mut mapping, "updated", &document.updated);
    for (key, value) in &document.extra {
        if !mapping.contains_key(key) {
            mapping.insert(key.clone(), value.clone());
        }
    }
    join_document(&mapping, &document.body)
}

fn insert_text(mapping: &mut Mapping, key: &str, text: &str) {
    mapping.insert(Value::from(key), Value::from(text));
}

fn field_to_yaml(value: &FieldValue) -> Value {
    match value {
        FieldValue::Text(text) => Value::from(text.as_str()),
        FieldValue::Integer(number) => Value::from(*number),
        FieldValue::List(items) => strings_to_yaml(items),
    }
}

fn strings_to_yaml(items: &[String]) -> Value {
    Value::Sequence(
        items
            .iter()
            .map(|item| Value::from(item.as_str()))
            .collect(),
    )
}

fn relations_to_yaml(relations: &[Relation]) -> Value {
    Value::Sequence(
        relations
            .iter()
            .map(|relation| {
                let mut entry = Mapping::new();
                insert_text(&mut entry, "type", relation.relation_type.as_str());
                insert_text(&mut entry, "target_id", &relation.target_id);
                Value::Mapping(entry)
            })
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_paper() -> ObjectDocument {
        let mut fields = FieldMap::new();
        fields.insert(
            "authors".into(),
            FieldValue::List(vec!["Ada Lovelace".into(), "Иван Петров".into()]),
        );
        fields.insert("year".into(), FieldValue::Integer(2023));
        fields.insert("arxiv_id".into(), FieldValue::Text("2301.10000".into()));
        fields.insert(
            "abstract".into(),
            FieldValue::Text(
                "First line: with colon\nSecond line with \"quotes\" and # hash".into(),
            ),
        );
        fields.insert("venue".into(), FieldValue::Text("yes".into()));
        fields.insert("stance".into(), FieldValue::Text("supports".into()));
        fields.insert("status".into(), FieldValue::Text("reading".into()));
        let mut extra = Mapping::new();
        extra.insert(Value::from("cssclasses"), Value::from("wide"));
        extra.insert(
            Value::from("custom"),
            Value::Sequence(vec![Value::from(1), Value::from("two")]),
        );
        ObjectDocument {
            id: "0b0f3a52-5a43-4a43-9d0c-6f1f8f1d2a11".into(),
            object_type: ObjectType::Paper,
            title: "Mode collapse: a survey".into(),
            tags: vec!["diversity".into(), "обзор".into()],
            created: "2026-12-06T10:00:00Z".into(),
            updated: "2026-12-06T11:30:00Z".into(),
            relations: vec![Relation {
                relation_type: RelationType::BuildsOn,
                target_id: "6d1c8b9e-0f55-4f0a-8a51-0a7f4b2f9c00".into(),
            }],
            fields,
            extra,
            body: "# Notes\n\nSee [[Mode Collapse]] and $x^2$.\n".into(),
        }
    }

    #[test]
    fn object_round_trips_without_loss() {
        let document = sample_paper();
        let text = render_object(&document).expect("render");
        let parsed = parse_object(&text, ObjectType::Concept, "fallback").expect("parse");
        assert!(parsed.complete);
        assert_eq!(parsed.document, document);
    }

    #[test]
    fn rendering_is_stable_across_round_trips() {
        let first = render_object(&sample_paper()).expect("render");
        let parsed = parse_object(&first, ObjectType::Paper, "fallback").expect("parse");
        let second = render_object(&parsed.document).expect("render again");
        assert_eq!(first, second);
    }

    #[test]
    fn ambiguous_scalars_stay_text() {
        let text = render_object(&sample_paper()).expect("render");
        let parsed = parse_object(&text, ObjectType::Paper, "fallback").expect("parse");
        assert_eq!(parsed.document.text_field("arxiv_id"), Some("2301.10000"));
        assert_eq!(parsed.document.text_field("venue"), Some("yes"));
    }

    #[test]
    fn unknown_keys_survive_in_original_order() {
        let text = "---\nid: abc\ntype: concept\ntitle: Entropy\nzeta: 1\nalpha: [x, y]\ncreated: 2026-01-01T00:00:00Z\nupdated: 2026-01-01T00:00:00Z\n---\nBody\n";
        let parsed = parse_object(text, ObjectType::Concept, "fallback").expect("parse");
        let keys: Vec<&str> = parsed
            .document
            .extra
            .keys()
            .filter_map(Value::as_str)
            .collect();
        assert_eq!(keys, vec!["zeta", "alpha"]);
        let rendered = render_object(&parsed.document).expect("render");
        let zeta = rendered.find("zeta").expect("zeta kept");
        let alpha = rendered.find("alpha").expect("alpha kept");
        assert!(zeta < alpha);
    }

    #[test]
    fn file_without_frontmatter_is_incomplete_and_gets_fallbacks() {
        let parsed = parse_object("Just a note\n", ObjectType::Idea, "Loose note").expect("parse");
        assert!(!parsed.complete);
        assert_eq!(parsed.document.object_type, ObjectType::Idea);
        assert_eq!(parsed.document.title, "Loose note");
        assert_eq!(parsed.document.body, "Just a note\n");
        assert_eq!(parsed.document.text_field("status"), Some("raw"));
        assert_eq!(parsed.document.id.len(), 36);
    }

    #[test]
    fn lenient_values_are_accepted() {
        let text = "---\nid: abc\ntype: paper\ntitle: T\nyear: \"2021\"\nauthors: Solo Author\ntags: \"one, #two\"\nstance: nonsense\ncreated: x\nupdated: y\n---\n";
        let parsed = parse_object(text, ObjectType::Paper, "fallback").expect("parse");
        let document = parsed.document;
        assert_eq!(document.integer_field("year"), Some(2021));
        assert_eq!(document.list_field("authors"), ["Solo Author".to_owned()]);
        assert_eq!(document.tags, vec!["one".to_owned(), "two".to_owned()]);
        assert_eq!(document.text_field("stance"), Some("unknown"));
    }

    #[test]
    fn malformed_yaml_is_a_parse_error() {
        let result = parse_object("---\ntitle: [unclosed\n---\n", ObjectType::Paper, "x");
        assert!(matches!(result, Err(PluraError::Parse(_))));
    }

    #[test]
    fn crlf_and_byte_order_mark_are_tolerated() {
        let text = "\u{feff}---\r\nid: abc\r\ntitle: Windows\r\n---\r\n\r\nBody\r\n";
        let raw = split_document(text).expect("split");
        let frontmatter = raw.frontmatter.expect("frontmatter");
        assert_eq!(
            frontmatter.get("title").and_then(Value::as_str),
            Some("Windows")
        );
        assert_eq!(raw.body, "Body\r\n");
    }

    #[test]
    fn unterminated_fence_is_treated_as_body() {
        let raw = split_document("---\nnot closed\n").expect("split");
        assert!(raw.frontmatter.is_none());
        assert_eq!(raw.body, "---\nnot closed\n");
    }
}
