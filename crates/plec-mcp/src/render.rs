use std::collections::BTreeMap;

use plec_core::{
    BoardView, FieldDefinition, FieldKind, FieldMap, FieldValue, Language, ObjectDetail,
    ObjectSummary, PlecError, PlecResult, SpaceState, TypeCount,
};
use serde_json::{Map, Value, json};

pub const LARGEST_PAGE: u32 = 100;

pub fn page_limit(requested: Option<u32>, default: u32) -> u32 {
    requested.unwrap_or(default).clamp(1, LARGEST_PAGE)
}

pub fn error_json(error: &PlecError) -> Value {
    let mut detail = Map::new();
    detail.insert("code".to_owned(), Value::from(error.code()));
    detail.insert("message".to_owned(), Value::from(error.to_string()));
    if let PlecError::RevisionConflict { current_revision } = error {
        detail.insert(
            "current_revision".to_owned(),
            Value::from(current_revision.as_str()),
        );
    }
    json!({ "error": detail })
}

fn field_value(
    name: &str,
    value: Value,
    kind: Option<FieldKind>,
) -> PlecResult<Option<FieldValue>> {
    let unsupported = || {
        let expected = match kind {
            Some(FieldKind::Checkbox) => "true, false or null",
            Some(FieldKind::Number) => "a number, text or null",
            _ => "text, an integer, a list of strings or null",
        };
        PlecError::invalid(format!("field '{name}' must be {expected}"))
    };
    match value {
        Value::Null => Ok(None),
        Value::String(text) => Ok(Some(FieldValue::Text(text))),
        Value::Bool(flag) if kind == Some(FieldKind::Checkbox) => Ok(Some(FieldValue::Bool(flag))),
        Value::Number(number) => match (number.as_i64(), number.as_f64(), kind) {
            (Some(integer), _, _) => Ok(Some(FieldValue::Integer(integer))),
            (None, Some(float), Some(FieldKind::Number)) => Ok(Some(FieldValue::Number(float))),
            _ => Err(unsupported()),
        },
        Value::Array(items) => items
            .into_iter()
            .map(|item| match item {
                Value::String(text) => Ok(text),
                Value::Number(number) => Ok(number.to_string()),
                _ => Err(unsupported()),
            })
            .collect::<PlecResult<Vec<String>>>()
            .map(|items| Some(FieldValue::List(items))),
        Value::Bool(_) | Value::Object(_) => Err(unsupported()),
    }
}

pub fn field_patch(
    fields: Map<String, Value>,
    definitions: &[FieldDefinition],
) -> PlecResult<BTreeMap<String, Option<FieldValue>>> {
    fields
        .into_iter()
        .map(|(name, value)| {
            let kind = definitions
                .iter()
                .find(|definition| definition.name == name)
                .map(|definition| definition.kind);
            let converted = field_value(&name, value, kind)?;
            Ok((name, converted))
        })
        .collect()
}

pub fn field_map(
    fields: Map<String, Value>,
    definitions: &[FieldDefinition],
) -> PlecResult<FieldMap> {
    Ok(field_patch(fields, definitions)?
        .into_iter()
        .filter_map(|(name, value)| value.map(|value| (name, value)))
        .collect())
}

pub fn filter_value(name: &str, value: Value) -> PlecResult<FieldValue> {
    match value {
        Value::String(text) => Ok(FieldValue::Text(text)),
        Value::Bool(flag) => Ok(FieldValue::Bool(flag)),
        Value::Number(number) => match number.as_i64() {
            Some(integer) => Ok(FieldValue::Integer(integer)),
            None => Ok(FieldValue::Number(number.as_f64().unwrap_or_default())),
        },
        Value::Array(items) => items
            .into_iter()
            .map(|item| match item {
                Value::String(text) => Ok(text),
                Value::Number(number) => Ok(number.to_string()),
                _ => Err(PlecError::invalid(format!(
                    "filter '{name}' must list text or numbers"
                ))),
            })
            .collect::<PlecResult<Vec<String>>>()
            .map(FieldValue::List),
        Value::Null | Value::Object(_) => Err(PlecError::invalid(format!(
            "filter '{name}' must be text, a number, true, false or a list"
        ))),
    }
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

fn field_json(field: &FieldDefinition) -> Value {
    let mut object = Map::new();
    object.insert("name".to_owned(), Value::from(field.name.as_str()));
    object.insert("label".to_owned(), Value::from(field.display_label()));
    object.insert("kind".to_owned(), Value::from(field.kind.as_str()));
    if field.kind == FieldKind::Choice {
        object.insert("choices".to_owned(), json!(field.choices));
        if let Some(default) = &field.default_choice {
            object.insert("default".to_owned(), Value::from(default.as_str()));
        }
    }
    object.insert("builtin".to_owned(), Value::from(field.builtin));
    Value::Object(object)
}

pub fn describe_space_json(state: &SpaceState, counts: &[TypeCount]) -> Value {
    let description = &state.description;
    let types: Vec<Value> = description
        .types
        .iter()
        .map(|definition| {
            let count = counts
                .iter()
                .find(|count| count.object_type == definition.id)
                .map_or(0, |count| count.count);
            json!({
                "id": definition.id,
                "name": definition.display_name(Language::English),
                "singular": definition.display_singular(Language::English),
                "folder": definition.folder,
                "builtin": definition.builtin.map(|kind| kind.as_str()),
                "icon": definition.icon,
                "color": definition.color.as_str(),
                "view": definition.view.as_str(),
                "group_by": definition.kanban_field().map(|field| field.name.as_str()),
                "hidden": definition.hidden,
                "count": count,
                "fields": definition.fields.iter().map(field_json).collect::<Vec<_>>(),
            })
        })
        .collect();
    let mut object = Map::new();
    object.insert(
        "preset".to_owned(),
        description
            .preset
            .as_deref()
            .map_or(Value::Null, Value::from),
    );
    object.insert("source".to_owned(), json!(state.source));
    object.insert("types".to_owned(), Value::Array(types));
    if let Some(project) = &description.project {
        object.insert("project".to_owned(), json!({ "root": project.root }));
    }
    if !state.problems.is_empty() {
        object.insert("problems".to_owned(), json!(state.problems));
    }
    Value::Object(object)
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
    use plec_core::ObjectType;
    use plec_core::space::research_description;

    fn paper_fields() -> &'static [FieldDefinition] {
        research_description().fields_of(&ObjectType::PAPER)
    }

    #[test]
    fn field_values_are_converted_from_json() {
        let fields: Map<String, Value> = serde_json::from_value(json!({
            "venue": "NeurIPS",
            "year": 2024,
            "authors": ["A", "B"],
            "method": null
        }))
        .expect("map");
        let patch = field_patch(fields.clone(), paper_fields()).expect("patch");
        assert_eq!(patch["venue"], Some(FieldValue::Text("NeurIPS".into())));
        assert_eq!(patch["year"], Some(FieldValue::Integer(2024)));
        assert_eq!(
            patch["authors"],
            Some(FieldValue::List(vec!["A".into(), "B".into()]))
        );
        assert_eq!(patch["method"], None);
        let map = field_map(fields, paper_fields()).expect("map");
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
            let error = field_patch(fields, paper_fields()).expect_err("unsupported");
            assert_eq!(error.code(), "invalid_argument");
        }
    }

    #[test]
    fn flags_and_fractions_are_accepted_by_the_fields_made_for_them() {
        let mut done = FieldDefinition::new("done", FieldKind::Checkbox);
        done.label = Some("Done".to_owned());
        let estimate = FieldDefinition::new("estimate", FieldKind::Number);
        let definitions = vec![done, estimate];
        let fields: Map<String, Value> =
            serde_json::from_value(json!({"done": true, "estimate": 1.5})).expect("map");
        let patch = field_patch(fields, &definitions).expect("patch");
        assert_eq!(patch["done"], Some(FieldValue::Bool(true)));
        assert_eq!(patch["estimate"], Some(FieldValue::Number(1.5)));
        let wrong: Map<String, Value> = serde_json::from_value(json!({"done": 2.5})).expect("map");
        assert!(field_patch(wrong, &definitions).is_err());
        assert_eq!(
            filter_value("done", json!(false)).expect("filter"),
            FieldValue::Bool(false)
        );
        assert_eq!(
            filter_value("sources", json!(["a.rs"])).expect("filter"),
            FieldValue::List(vec!["a.rs".to_owned()])
        );
        assert!(filter_value("x", json!(null)).is_err());
    }

    #[test]
    fn conflict_error_carries_the_current_revision() {
        let error = PlecError::RevisionConflict {
            current_revision: "abc".into(),
        };
        let value = error_json(&error);
        assert_eq!(value["error"]["code"], "revision_conflict");
        assert_eq!(value["error"]["current_revision"], "abc");
        let missing = error_json(&PlecError::not_found("object 'x'"));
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
