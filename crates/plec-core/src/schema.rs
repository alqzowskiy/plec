use serde::{Deserialize, Serialize};
use serde_yaml::{Mapping, Value};

use crate::error::{PlecError, PlecResult};
use crate::model::{BuiltinKind, FieldMap, FieldValue, ObjectType, number_text};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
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

impl FieldKind {
    pub const ALL: [FieldKind; 9] = [
        FieldKind::Text,
        FieldKind::LongText,
        FieldKind::Integer,
        FieldKind::Number,
        FieldKind::List,
        FieldKind::Choice,
        FieldKind::Date,
        FieldKind::Checkbox,
        FieldKind::Url,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            FieldKind::Text => "text",
            FieldKind::LongText => "long_text",
            FieldKind::Integer => "integer",
            FieldKind::List => "list",
            FieldKind::Choice => "choice",
            FieldKind::Number => "number",
            FieldKind::Date => "date",
            FieldKind::Checkbox => "checkbox",
            FieldKind::Url => "url",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL.into_iter().find(|kind| kind.as_str() == wanted)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldPlacement {
    Property,
    WhenSet,
    Body,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FieldSpec {
    pub name: &'static str,
    pub kind: FieldKind,
    pub choices: &'static [&'static str],
    pub default_choice: Option<&'static str>,
    pub placement: FieldPlacement,
}

const fn plain(name: &'static str, kind: FieldKind) -> FieldSpec {
    FieldSpec {
        name,
        kind,
        choices: &[],
        default_choice: None,
        placement: FieldPlacement::Property,
    }
}

const fn placed(spec: FieldSpec, placement: FieldPlacement) -> FieldSpec {
    FieldSpec { placement, ..spec }
}

const fn choice(
    name: &'static str,
    choices: &'static [&'static str],
    default_choice: Option<&'static str>,
) -> FieldSpec {
    FieldSpec {
        name,
        kind: FieldKind::Choice,
        choices,
        default_choice,
        placement: FieldPlacement::Property,
    }
}

pub const STANCES: &[&str] = &["supports", "contradicts", "neutral", "unknown"];
pub const PAPER_STATUSES: &[&str] = &["to_read", "reading", "read"];
pub const IDEA_STATUSES: &[&str] = &["raw", "developing", "tested", "dropped"];
pub const PIPELINE_STAGES: &[&str] = &["diagnose", "gaps", "collect", "train", "measure"];

const PAPER_FIELDS: &[FieldSpec] = &[
    plain("authors", FieldKind::List),
    plain("year", FieldKind::Integer),
    plain("venue", FieldKind::Text),
    plain("url", FieldKind::Text),
    plain("arxiv_id", FieldKind::Text),
    plain("doi", FieldKind::Text),
    plain("abstract", FieldKind::LongText),
    plain("pdf", FieldKind::Text),
    plain("directions", FieldKind::List),
    plain("method", FieldKind::Text),
    plain("metric", FieldKind::Text),
    choice("stance", STANCES, Some("unknown")),
    choice("status", PAPER_STATUSES, Some("to_read")),
];

const CONCEPT_FIELDS: &[FieldSpec] = &[
    plain("aliases", FieldKind::List),
    plain("directions", FieldKind::List),
];

const IDEA_FIELDS: &[FieldSpec] = &[
    choice("status", IDEA_STATUSES, Some("raw")),
    plain("directions", FieldKind::List),
    placed(
        choice("pipeline_stage", PIPELINE_STAGES, None),
        FieldPlacement::WhenSet,
    ),
];

const DIRECTION_FIELDS: &[FieldSpec] = &[placed(
    plain("description", FieldKind::LongText),
    FieldPlacement::Body,
)];

pub const RESERVED_FIELD_NAMES: &[&str] = &[
    "id",
    "type",
    "title",
    "tags",
    "relations",
    "created",
    "updated",
];

pub fn builtin_field_specs(kind: BuiltinKind) -> &'static [FieldSpec] {
    match kind {
        BuiltinKind::Paper => PAPER_FIELDS,
        BuiltinKind::Concept => CONCEPT_FIELDS,
        BuiltinKind::Idea => IDEA_FIELDS,
        BuiltinKind::Direction => DIRECTION_FIELDS,
    }
}

pub fn field_specs(object_type: &ObjectType) -> &'static [FieldSpec] {
    object_type.builtin().map_or(&[], builtin_field_specs)
}

pub fn field_spec(object_type: &ObjectType, name: &str) -> Option<&'static FieldSpec> {
    field_specs(object_type)
        .iter()
        .find(|spec| spec.name == name)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FieldDefinition {
    pub name: String,
    pub label: Option<String>,
    pub kind: FieldKind,
    pub choices: Vec<String>,
    pub default_choice: Option<String>,
    pub placement: FieldPlacement,
    pub builtin: bool,
    pub extra: Mapping,
}

impl FieldDefinition {
    pub fn new(name: &str, kind: FieldKind) -> Self {
        Self {
            name: name.to_owned(),
            label: None,
            kind,
            choices: Vec::new(),
            default_choice: None,
            placement: FieldPlacement::Property,
            builtin: false,
            extra: Mapping::new(),
        }
    }

    pub fn from_spec(spec: &FieldSpec) -> Self {
        Self {
            name: spec.name.to_owned(),
            label: None,
            kind: spec.kind,
            choices: spec
                .choices
                .iter()
                .map(|choice| (*choice).to_owned())
                .collect(),
            default_choice: spec.default_choice.map(str::to_owned),
            placement: spec.placement,
            builtin: true,
            extra: Mapping::new(),
        }
    }

    pub fn display_label(&self) -> String {
        match &self.label {
            Some(label) => label.clone(),
            None => humanize(&self.name),
        }
    }
}

pub fn humanize(name: &str) -> String {
    let spaced = name.replace('_', " ");
    let trimmed = spaced.trim();
    let mut characters = trimmed.chars();
    match characters.next() {
        Some(first) => first.to_uppercase().chain(characters).collect(),
        None => String::new(),
    }
}

pub fn builtin_field_definitions(kind: BuiltinKind) -> Vec<FieldDefinition> {
    builtin_field_specs(kind)
        .iter()
        .map(FieldDefinition::from_spec)
        .collect()
}

pub fn normalize_field(
    object_type: &ObjectType,
    name: &str,
    value: FieldValue,
) -> PlecResult<Option<FieldValue>> {
    let definitions = object_type
        .builtin()
        .map(builtin_field_definitions)
        .unwrap_or_default();
    normalize_named(object_type, &definitions, name, value)
}

pub fn normalize_named(
    object_type: &ObjectType,
    definitions: &[FieldDefinition],
    name: &str,
    value: FieldValue,
) -> PlecResult<Option<FieldValue>> {
    let field = definitions
        .iter()
        .find(|field| field.name == name)
        .ok_or_else(|| unknown_field(object_type, definitions, name))?;
    normalize_value(field, value)
}

pub fn unknown_field(
    object_type: &ObjectType,
    definitions: &[FieldDefinition],
    name: &str,
) -> PlecError {
    let known: Vec<&str> = definitions
        .iter()
        .map(|field| field.name.as_str())
        .collect();
    if known.is_empty() {
        return PlecError::invalid(format!(
            "unknown field '{name}' for {object_type}, it has no fields"
        ));
    }
    PlecError::invalid(format!(
        "unknown field '{name}' for {object_type}, expected one of: {}",
        known.join(", ")
    ))
}

pub fn normalize_value(
    field: &FieldDefinition,
    value: FieldValue,
) -> PlecResult<Option<FieldValue>> {
    match field.kind {
        FieldKind::Text | FieldKind::LongText | FieldKind::Url => normalize_text(field, value),
        FieldKind::Integer => normalize_integer(field, value),
        FieldKind::List => normalize_list(value),
        FieldKind::Choice => normalize_choice(field, value),
        FieldKind::Number => normalize_number(field, value),
        FieldKind::Date => normalize_date(field, value),
        FieldKind::Checkbox => normalize_checkbox(field, value),
    }
}

fn expects(field: &FieldDefinition, what: &str, got: &FieldValue) -> PlecError {
    let shown = match got {
        FieldValue::List(_) => "a list".to_owned(),
        FieldValue::Bool(flag) => flag.to_string(),
        other => format!("'{}'", other.searchable_text()),
    };
    PlecError::invalid(format!(
        "field '{}' expects {what}, got {shown}",
        field.name
    ))
}

fn normalize_text(field: &FieldDefinition, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let text = match value {
        FieldValue::Text(text) | FieldValue::Date(text) => text,
        FieldValue::Integer(number) => number.to_string(),
        other => return Err(expects(field, "text", &other)),
    };
    let trimmed = text.trim();
    Ok((!trimmed.is_empty()).then(|| FieldValue::Text(trimmed.to_owned())))
}

fn normalize_integer(field: &FieldDefinition, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    match value {
        FieldValue::Integer(number) => Ok(Some(FieldValue::Integer(number))),
        FieldValue::Number(number) if number.fract() == 0.0 && number.abs() < 9.0e15 => {
            Ok(Some(FieldValue::Integer(number as i64)))
        }
        FieldValue::Text(text) if text.trim().is_empty() => Ok(None),
        FieldValue::Text(text) => text
            .trim()
            .parse::<i64>()
            .map(|number| Some(FieldValue::Integer(number)))
            .map_err(|_| {
                PlecError::invalid(format!(
                    "field '{}' expects an integer, got '{text}'",
                    field.name
                ))
            }),
        other => Err(expects(field, "an integer", &other)),
    }
}

fn normalize_list(value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let items = match value {
        FieldValue::List(items) => items,
        FieldValue::Text(text) | FieldValue::Date(text) => vec![text],
        other => vec![other.searchable_text()],
    };
    let cleaned = clean_list(items);
    Ok((!cleaned.is_empty()).then_some(FieldValue::List(cleaned)))
}

fn normalize_choice(field: &FieldDefinition, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let text = match value {
        FieldValue::Text(text) => text.trim().to_lowercase(),
        _ => {
            return Err(PlecError::invalid(format!(
                "field '{}' expects one of: {}",
                field.name,
                field.choices.join(", ")
            )));
        }
    };
    if text.is_empty() {
        return Ok(field
            .default_choice
            .as_ref()
            .map(|choice| FieldValue::Text(choice.clone())));
    }
    if field.choices.contains(&text) {
        Ok(Some(FieldValue::Text(text)))
    } else {
        Err(PlecError::invalid(format!(
            "field '{}' must be one of: {}, got '{text}'",
            field.name,
            field.choices.join(", ")
        )))
    }
}

pub fn parse_number(text: &str) -> Option<f64> {
    let trimmed = text.trim();
    let candidate = if !trimmed.contains('.') && trimmed.matches(',').count() == 1 {
        trimmed.replace(',', ".")
    } else {
        trimmed.to_owned()
    };
    candidate
        .parse::<f64>()
        .ok()
        .filter(|number| number.is_finite())
        .map(|number| if number == 0.0 { 0.0 } else { number })
}

fn normalize_number(field: &FieldDefinition, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    match value {
        FieldValue::Number(number) if number.is_finite() => {
            Ok(Some(FieldValue::Number(if number == 0.0 {
                0.0
            } else {
                number
            })))
        }
        FieldValue::Integer(number) => Ok(Some(FieldValue::Number(number as f64))),
        FieldValue::Text(text) if text.trim().is_empty() => Ok(None),
        FieldValue::Text(ref text) => parse_number(text)
            .map(|number| Some(FieldValue::Number(number)))
            .ok_or_else(|| expects(field, "a number", &value)),
        other => Err(expects(field, "a number", &other)),
    }
}

pub fn parse_date(text: &str) -> Option<String> {
    let trimmed = text.trim();
    let prefix = trimmed.get(..10).filter(|prefix| prefix.is_ascii())?;
    let rest = &trimmed[10..];
    if !(rest.is_empty() || rest.starts_with('T') || rest.starts_with(' ')) {
        return None;
    }
    let bytes = prefix.as_bytes();
    if bytes[4] != b'-' || bytes[7] != b'-' {
        return None;
    }
    let year: i32 = prefix[..4].parse().ok()?;
    let month: u8 = prefix[5..7].parse().ok()?;
    let day: u8 = prefix[8..10].parse().ok()?;
    let month = time::Month::try_from(month).ok()?;
    time::Date::from_calendar_date(year, month, day).ok()?;
    Some(prefix.to_owned())
}

fn normalize_date(field: &FieldDefinition, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    match value {
        FieldValue::Text(ref text) | FieldValue::Date(ref text) => {
            if text.trim().is_empty() {
                return Ok(None);
            }
            parse_date(text)
                .map(|date| Some(FieldValue::Date(date)))
                .ok_or_else(|| expects(field, "a date like 2026-12-31", &value))
        }
        other => Err(expects(field, "a date like 2026-12-31", &other)),
    }
}

pub fn parse_checkbox(text: &str) -> Option<bool> {
    match text.trim().to_lowercase().as_str() {
        "true" | "yes" | "y" | "on" | "1" | "x" | "да" => Some(true),
        "false" | "no" | "n" | "off" | "0" | "нет" => Some(false),
        _ => None,
    }
}

fn normalize_checkbox(
    field: &FieldDefinition,
    value: FieldValue,
) -> PlecResult<Option<FieldValue>> {
    match value {
        FieldValue::Bool(flag) => Ok(Some(FieldValue::Bool(flag))),
        FieldValue::Integer(0) => Ok(Some(FieldValue::Bool(false))),
        FieldValue::Integer(1) => Ok(Some(FieldValue::Bool(true))),
        FieldValue::Text(text) if text.trim().is_empty() => Ok(None),
        FieldValue::Text(ref text) => parse_checkbox(text)
            .map(|flag| Some(FieldValue::Bool(flag)))
            .ok_or_else(|| expects(field, "true or false", &value)),
        other => Err(expects(field, "true or false", &other)),
    }
}

pub fn scalar_text(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Number(number) => Some(number.to_string()),
        Value::Bool(flag) => Some(flag.to_string()),
        _ => None,
    }
}

pub fn text_list(value: &Value) -> Vec<String> {
    match value {
        Value::Sequence(items) => items.iter().filter_map(scalar_text).collect(),
        other => scalar_text(other).into_iter().collect(),
    }
}

fn yaml_candidate(field: &FieldDefinition, value: &Value) -> Option<FieldValue> {
    match field.kind {
        FieldKind::List => Some(FieldValue::List(text_list(value))),
        FieldKind::Integer => match value {
            Value::Number(number) => number
                .as_i64()
                .or_else(|| number.as_f64().map(|float| float.round() as i64))
                .map(FieldValue::Integer),
            other => scalar_text(other).map(FieldValue::Text),
        },
        FieldKind::Number => match value {
            Value::Number(number) => number
                .as_f64()
                .filter(|float| float.is_finite())
                .map(FieldValue::Number),
            other => scalar_text(other).map(FieldValue::Text),
        },
        FieldKind::Checkbox => match value {
            Value::Bool(flag) => Some(FieldValue::Bool(*flag)),
            Value::Number(number) => number.as_i64().map(FieldValue::Integer),
            other => scalar_text(other).map(FieldValue::Text),
        },
        FieldKind::Text
        | FieldKind::LongText
        | FieldKind::Choice
        | FieldKind::Url
        | FieldKind::Date => match value {
            Value::Sequence(_) => Some(FieldValue::Text(text_list(value).join(", "))),
            other => scalar_text(other).map(FieldValue::Text),
        },
    }
}

pub fn lenient_value(field: &FieldDefinition, value: &Value) -> Option<FieldValue> {
    let candidate = yaml_candidate(field, value)?;
    normalize_value(field, candidate).ok().flatten()
}

pub fn conform_value(field: &FieldDefinition, value: FieldValue) -> Option<FieldValue> {
    normalize_value(field, value.clone()).unwrap_or(Some(value))
}

pub fn value_to_yaml(value: &FieldValue) -> Value {
    match value {
        FieldValue::Text(text) | FieldValue::Date(text) => Value::from(text.as_str()),
        FieldValue::Integer(number) => Value::from(*number),
        FieldValue::List(items) => Value::Sequence(
            items
                .iter()
                .map(|item| Value::from(item.as_str()))
                .collect(),
        ),
        FieldValue::Bool(flag) => Value::from(*flag),
        FieldValue::Number(number) => {
            if number.fract() == 0.0 && number.abs() < 9.0e15 {
                Value::from(*number as i64)
            } else {
                Value::from(*number)
            }
        }
    }
}

pub fn display_value(value: &FieldValue) -> String {
    match value {
        FieldValue::Number(number) => number_text(*number),
        other => other.searchable_text(),
    }
}

pub fn fold_into_body(lead: &str, body: &str) -> String {
    let lead = lead.trim();
    if lead.is_empty() {
        return body.to_owned();
    }
    let rest = body.trim_start_matches(['\n', '\r']);
    if rest.trim().is_empty() {
        lead.to_owned()
    } else {
        format!("{lead}\n\n{rest}")
    }
}

pub fn clean_list(items: Vec<String>) -> Vec<String> {
    let mut cleaned: Vec<String> = Vec::new();
    for item in items {
        let trimmed = item.trim();
        if !trimmed.is_empty() && !cleaned.iter().any(|existing| existing == trimmed) {
            cleaned.push(trimmed.to_owned());
        }
    }
    cleaned
}

pub fn apply_defaults(definitions: &[FieldDefinition], fields: &mut FieldMap) {
    for field in definitions {
        if let Some(default_choice) = &field.default_choice {
            fields
                .entry(field.name.clone())
                .or_insert_with(|| FieldValue::Text(default_choice.clone()));
        }
    }
}

pub fn apply_default_choices(object_type: &ObjectType, fields: &mut FieldMap) {
    for spec in field_specs(object_type) {
        if let Some(default_choice) = spec.default_choice {
            fields
                .entry(spec.name.to_owned())
                .or_insert_with(|| FieldValue::Text(default_choice.to_owned()));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn field(kind: FieldKind) -> FieldDefinition {
        FieldDefinition::new("value", kind)
    }

    #[test]
    fn choice_is_validated_against_allowed_values() {
        let accepted = normalize_field(
            &ObjectType::PAPER,
            "stance",
            FieldValue::Text("Supports".into()),
        );
        assert_eq!(accepted, Ok(Some(FieldValue::Text("supports".into()))));
        let rejected = normalize_field(
            &ObjectType::PAPER,
            "stance",
            FieldValue::Text("maybe".into()),
        );
        assert!(matches!(rejected, Err(PlecError::InvalidArgument(_))));
    }

    #[test]
    fn empty_choice_falls_back_to_default_or_none() {
        let status = normalize_field(&ObjectType::IDEA, "status", FieldValue::Text(String::new()));
        assert_eq!(status, Ok(Some(FieldValue::Text("raw".into()))));
        let stage = normalize_field(
            &ObjectType::IDEA,
            "pipeline_stage",
            FieldValue::Text(String::new()),
        );
        assert_eq!(stage, Ok(None));
    }

    #[test]
    fn unknown_field_is_rejected_with_known_names() {
        let error = normalize_field(&ObjectType::CONCEPT, "year", FieldValue::Integer(2024))
            .expect_err("year is not a concept field");
        assert!(error.to_string().contains("aliases"));
    }

    #[test]
    fn list_is_trimmed_and_deduplicated() {
        let value = FieldValue::List(vec![" a ".into(), "b".into(), "a".into(), " ".into()]);
        let normalized = normalize_field(&ObjectType::PAPER, "authors", value);
        assert_eq!(
            normalized,
            Ok(Some(FieldValue::List(vec!["a".into(), "b".into()])))
        );
    }

    #[test]
    fn integer_accepts_numeric_text() {
        let normalized =
            normalize_field(&ObjectType::PAPER, "year", FieldValue::Text("2023".into()));
        assert_eq!(normalized, Ok(Some(FieldValue::Integer(2023))));
    }

    #[test]
    fn pipeline_stage_is_shown_only_when_a_file_has_one() {
        let placements: Vec<(&str, FieldPlacement)> = field_specs(&ObjectType::IDEA)
            .iter()
            .map(|spec| (spec.name, spec.placement))
            .collect();
        assert_eq!(
            placements,
            vec![
                ("status", FieldPlacement::Property),
                ("directions", FieldPlacement::Property),
                ("pipeline_stage", FieldPlacement::WhenSet),
            ]
        );
        assert!(
            field_specs(&ObjectType::PAPER)
                .iter()
                .all(|spec| spec.placement == FieldPlacement::Property)
        );
    }

    #[test]
    fn a_direction_description_belongs_in_the_body() {
        let description = field_spec(&ObjectType::DIRECTION, "description").expect("description");
        assert_eq!(description.placement, FieldPlacement::Body);
        assert_eq!(
            fold_into_body("  Why models drift. ", "\nNotes.\n"),
            "Why models drift.\n\nNotes.\n"
        );
        assert_eq!(
            fold_into_body("Why models drift.", "\n"),
            "Why models drift."
        );
        assert_eq!(fold_into_body("  ", "Notes."), "Notes.");
    }

    #[test]
    fn defaults_are_applied_only_to_missing_choices() {
        let mut fields = FieldMap::new();
        fields.insert("status".into(), FieldValue::Text("read".into()));
        apply_default_choices(&ObjectType::PAPER, &mut fields);
        assert_eq!(fields["status"], FieldValue::Text("read".into()));
        assert_eq!(fields["stance"], FieldValue::Text("unknown".into()));
    }

    #[test]
    fn custom_types_have_no_built_in_fields() {
        let task = ObjectType::new("task").expect("task");
        assert!(field_specs(&task).is_empty());
        let error =
            normalize_field(&task, "status", FieldValue::Text("x".into())).expect_err("no fields");
        assert!(error.to_string().contains("no fields"));
    }

    #[test]
    fn dates_accept_a_time_part_and_reject_impossible_days() {
        let date = field(FieldKind::Date);
        assert_eq!(
            normalize_value(&date, FieldValue::Text("2026-12-31".into())),
            Ok(Some(FieldValue::Date("2026-12-31".into())))
        );
        assert_eq!(
            normalize_value(&date, FieldValue::Text("2026-02-03T10:00:00Z".into())),
            Ok(Some(FieldValue::Date("2026-02-03".into())))
        );
        assert_eq!(
            normalize_value(&date, FieldValue::Text("2026-02-03 09:30".into())),
            Ok(Some(FieldValue::Date("2026-02-03".into())))
        );
        assert_eq!(
            normalize_value(&date, FieldValue::Text(" ".into())),
            Ok(None)
        );
        for invalid in ["2026-02-30", "tomorrow", "2026/02/03", "2026-02-031"] {
            assert!(
                normalize_value(&date, FieldValue::Text(invalid.into())).is_err(),
                "{invalid}"
            );
        }
        assert!(normalize_value(&date, FieldValue::Integer(20261231)).is_err());
    }

    #[test]
    fn checkboxes_read_common_spellings() {
        let checkbox = field(FieldKind::Checkbox);
        for (text, expected) in [
            ("yes", true),
            ("No", false),
            ("TRUE", true),
            ("off", false),
            ("1", true),
        ] {
            assert_eq!(
                normalize_value(&checkbox, FieldValue::Text(text.into())),
                Ok(Some(FieldValue::Bool(expected))),
                "{text}"
            );
        }
        assert_eq!(
            normalize_value(&checkbox, FieldValue::Integer(0)),
            Ok(Some(FieldValue::Bool(false)))
        );
        assert!(normalize_value(&checkbox, FieldValue::Text("maybe".into())).is_err());
    }

    #[test]
    fn numbers_accept_text_and_integers() {
        let number = field(FieldKind::Number);
        assert_eq!(
            normalize_value(&number, FieldValue::Text(" 2.5 ".into())),
            Ok(Some(FieldValue::Number(2.5)))
        );
        assert_eq!(
            normalize_value(&number, FieldValue::Text("3,25".into())),
            Ok(Some(FieldValue::Number(3.25)))
        );
        assert_eq!(
            normalize_value(&number, FieldValue::Integer(7)),
            Ok(Some(FieldValue::Number(7.0)))
        );
        assert!(normalize_value(&number, FieldValue::Text("many".into())).is_err());
        assert!(normalize_value(&number, FieldValue::Bool(true)).is_err());
        assert_eq!(
            normalize_value(&number, FieldValue::Number(-0.0)),
            Ok(Some(FieldValue::Number(0.0)))
        );
    }

    #[test]
    fn text_fields_refuse_flags_and_fractions() {
        let text = field(FieldKind::Text);
        assert!(normalize_value(&text, FieldValue::Bool(true)).is_err());
        assert!(normalize_value(&text, FieldValue::Number(1.5)).is_err());
        assert_eq!(
            normalize_value(&text, FieldValue::Integer(12)),
            Ok(Some(FieldValue::Text("12".into())))
        );
        let url = field(FieldKind::Url);
        assert_eq!(
            normalize_value(&url, FieldValue::Text(" https://plec.dev ".into())),
            Ok(Some(FieldValue::Text("https://plec.dev".into())))
        );
    }

    #[test]
    fn yaml_values_are_read_leniently_by_kind() {
        let checkbox = field(FieldKind::Checkbox);
        assert_eq!(
            lenient_value(&checkbox, &Value::Bool(true)),
            Some(FieldValue::Bool(true))
        );
        assert_eq!(
            lenient_value(&checkbox, &Value::from("no")),
            Some(FieldValue::Bool(false))
        );
        assert_eq!(lenient_value(&checkbox, &Value::from("perhaps")), None);
        let number = field(FieldKind::Number);
        assert_eq!(
            lenient_value(&number, &Value::from(4)),
            Some(FieldValue::Number(4.0))
        );
        assert_eq!(
            lenient_value(&number, &Value::from("0.5")),
            Some(FieldValue::Number(0.5))
        );
        let date = field(FieldKind::Date);
        assert_eq!(
            lenient_value(&date, &Value::from("2026-12-11T08:00:00")),
            Some(FieldValue::Date("2026-12-11".into()))
        );
        assert_eq!(lenient_value(&date, &Value::from("soon")), None);
    }

    #[test]
    fn values_become_yaml_of_their_kind() {
        assert_eq!(value_to_yaml(&FieldValue::Number(3.0)), Value::from(3));
        assert_eq!(value_to_yaml(&FieldValue::Number(0.5)), Value::from(0.5));
        assert_eq!(value_to_yaml(&FieldValue::Bool(false)), Value::from(false));
        assert_eq!(
            value_to_yaml(&FieldValue::Date("2026-01-02".into())),
            Value::from("2026-01-02")
        );
    }

    #[test]
    fn names_are_humanized_for_labels() {
        assert_eq!(humanize("due_date"), "Due date");
        assert_eq!(humanize("status"), "Status");
        let mut labelled = FieldDefinition::new("due", FieldKind::Date);
        labelled.label = Some("Deadline".into());
        assert_eq!(labelled.display_label(), "Deadline");
        assert_eq!(FieldKind::parse(" Long_Text "), Some(FieldKind::LongText));
        assert_eq!(FieldKind::parse("rich"), None);
    }
}
