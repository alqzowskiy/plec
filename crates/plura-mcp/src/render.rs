use std::collections::BTreeMap;

use plura_core::{
    BoardView, FieldMap, FieldValue, ObjectDetail, ObjectSummary, PluraError, PluraResult,
};
use serde_json::{Map, Value, json};

pub const LARGEST_PAGE: u32 = 100;

pub fn page_limit(requested: Option<u32>, default: u32) -> u32 {
    requested.unwrap_or(default).clamp(1, LARGEST_PAGE)
}

pub fn error_json(error: &PluraError) -> Value {
    let mut detail = Map::new();
    detail.insert("code".to_owned(), Value::from(error.code()));
    detail.insert("message".to_owned(), Value::from(error.to_string()));
    if let PluraError::RevisionConflict { current_revision } = error {
        detail.insert(
            "current_revision".to_owned(),
            Value::from(current_revision.as_str()),
        );
    }
    json!({ "error": detail })
}

fn field_value(name: &str, value: Value) -> PluraResult<Option<FieldValue>> {
    let unsupported = || {
        PluraError::invalid(format!(
            "field '{name}' must be text, an integer, a list of strings or null"
        ))
    };
    match value {
        Value::Null => Ok(None),
        Value::String(text) => Ok(Some(FieldValue::Text(text))),
        Value::Number(number) => number
            .as_i64()
            .map(|integer| Some(FieldValue::Integer(integer)))
            .ok_or_else(unsupported),
        Value::Array(items) => items
            .into_iter()
            .map(|item| match item {
                Value::String(text) => Ok(text),
                Value::Number(number) => Ok(number.to_string()),
                _ => Err(unsupported()),
            })
            .collect::<PluraResult<Vec<String>>>()
            .map(|items| Some(FieldValue::List(items))),
        Value::Bool(_) | Value::Object(_) => Err(unsupported()),
    }
}

pub fn field_patch(
    fields: Map<String, Value>,
) -> PluraResult<BTreeMap<String, Option<FieldValue>>> {
    fields
        .into_iter()
        .map(|(name, value)| {
            let converted = field_value(&name, value)?;
            Ok((name, converted))
        })
        .collect()
}

pub fn field_map(fields: Map<String, Value>) -> PluraResult<FieldMap> {
    Ok(field_patch(fields)?
        .into_iter()
        .filter_map(|(name, value)| value.map(|value| (name, value)))
        .collect())
}

pub fn summary_json(summary: &ObjectSummary) -> Value {
    let mut object = Map::new();
    object.insert("id".to_owned(), Value::from(summary.id.as_str()));
    object.insert("type".to_owned(), json!(summary.object_type));
    object.insert("title".to_owned(), Value::from(summary.title.as_str()));
    object.insert(
        "revision".to_owned(),
        Value::from(summary.revision.as_str()),
    );
    object.insert("updated".to_owned(), Value::from(summary.updated.as_str()));
    if !summary.fields.is_empty() {
        object.insert("fields".to_owned(), json!(summary.fields));
    }
    if !summary.tags.is_empty() {
        object.insert("tags".to_owned(), json!(summary.tags));
    }
    Value::Object(object)
}

pub fn brief_json(detail: &ObjectDetail) -> Value {
    json!({
        "id": detail.id,
        "type": detail.object_type,
        "title": detail.title,
        "path": detail.path,
        "revision": detail.revision,
    })
}

pub fn saved_json(detail: &ObjectDetail) -> Value {
    let fields: FieldMap = detail
        .fields
        .iter()
        .filter(|(name, _)| name.as_str() != "abstract")
        .map(|(name, value)| (name.clone(), value.clone()))
        .collect();
    json!({
        "id": detail.id,
        "type": detail.object_type,
        "title": detail.title,
        "path": detail.path,
        "revision": detail.revision,
        "fields": fields,
        "tags": detail.tags,
    })
}

pub fn relations_json(detail: &ObjectDetail) -> Value {
    json!({
        "id": detail.id,
        "revision": detail.revision,
        "relations": detail.relations,
    })
}

pub fn board_json(view: &BoardView, offset: u32, limit: u32) -> Value {
    let skip = offset as usize;
    let take = limit as usize;
    let items: Vec<_> = view.items.iter().skip(skip).take(take).collect();
    let edges: Vec<_> = view.edges.iter().skip(skip).take(take).collect();
    let has_more = skip + take < view.items.len() || skip + take < view.edges.len();
    json!({
        "name": view.name,
        "path": view.path,
        "revision": view.revision,
        "sections": view.sections,
        "items": items,
        "edges": edges,
        "total_items": view.items.len(),
        "total_edges": view.edges.len(),
        "offset": offset,
        "has_more": has_more,
    })
}

pub fn board_item_json(view: &BoardView, item_id: &str) -> Value {
    view.items
        .iter()
        .find(|item| item.id == item_id)
        .map_or(Value::Null, |item| json!(item))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn field_values_are_converted_from_json() {
        let fields: Map<String, Value> = serde_json::from_value(json!({
            "venue": "NeurIPS",
            "year": 2024,
            "authors": ["A", "B"],
            "method": null
        }))
        .expect("map");
        let patch = field_patch(fields.clone()).expect("patch");
        assert_eq!(patch["venue"], Some(FieldValue::Text("NeurIPS".into())));
        assert_eq!(patch["year"], Some(FieldValue::Integer(2024)));
        assert_eq!(
            patch["authors"],
            Some(FieldValue::List(vec!["A".into(), "B".into()]))
        );
        assert_eq!(patch["method"], None);
        let map = field_map(fields).expect("map");
        assert_eq!(map.len(), 3);
        assert!(!map.contains_key("method"));
    }

    #[test]
    fn unsupported_field_values_are_rejected() {
        for value in [
            json!(true),
            json!({"a": 1}),
            json!(1.5),
            json!([["nested"]]),
        ] {
            let mut fields = Map::new();
            fields.insert("venue".to_owned(), value);
            let error = field_patch(fields).expect_err("unsupported");
            assert_eq!(error.code(), "invalid_argument");
        }
    }

    #[test]
    fn conflict_error_carries_the_current_revision() {
        let error = PluraError::RevisionConflict {
            current_revision: "abc".into(),
        };
        let value = error_json(&error);
        assert_eq!(value["error"]["code"], "revision_conflict");
        assert_eq!(value["error"]["current_revision"], "abc");
        let missing = error_json(&PluraError::not_found("object 'x'"));
        assert_eq!(missing["error"]["code"], "not_found");
        assert!(missing["error"].get("current_revision").is_none());
    }

    #[test]
    fn page_limit_is_clamped() {
        assert_eq!(page_limit(None, 50), 50);
        assert_eq!(page_limit(Some(0), 50), 1);
        assert_eq!(page_limit(Some(1000), 50), 100);
    }
}
