use crate::error::{PlecError, PlecResult};
use crate::model::{FieldMap, FieldValue, ObjectType};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FieldKind {
    Text,
    LongText,
    Integer,
    List,
    Choice,
}

impl FieldKind {
    pub fn as_str(self) -> &'static str {
        match self {
            FieldKind::Text => "text",
            FieldKind::LongText => "long_text",
            FieldKind::Integer => "integer",
            FieldKind::List => "list",
            FieldKind::Choice => "choice",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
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

pub fn field_specs(object_type: ObjectType) -> &'static [FieldSpec] {
    match object_type {
        ObjectType::Paper => PAPER_FIELDS,
        ObjectType::Concept => CONCEPT_FIELDS,
        ObjectType::Idea => IDEA_FIELDS,
        ObjectType::Direction => DIRECTION_FIELDS,
    }
}

pub fn field_spec(object_type: ObjectType, name: &str) -> Option<&'static FieldSpec> {
    field_specs(object_type)
        .iter()
        .find(|spec| spec.name == name)
}

pub fn normalize_field(
    object_type: ObjectType,
    name: &str,
    value: FieldValue,
) -> PlecResult<Option<FieldValue>> {
    let spec = field_spec(object_type, name).ok_or_else(|| {
        let known: Vec<&str> = field_specs(object_type)
            .iter()
            .map(|spec| spec.name)
            .collect();
        PlecError::invalid(format!(
            "unknown field '{name}' for {}, expected one of: {}",
            object_type.as_str(),
            known.join(", ")
        ))
    })?;
    match spec.kind {
        FieldKind::Text | FieldKind::LongText => normalize_text(spec, value),
        FieldKind::Integer => normalize_integer(spec, value),
        FieldKind::List => normalize_list(spec, value),
        FieldKind::Choice => normalize_choice(spec, value),
    }
}

fn normalize_text(spec: &FieldSpec, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let text = match value {
        FieldValue::Text(text) => text,
        FieldValue::Integer(number) => number.to_string(),
        FieldValue::List(_) => {
            return Err(PlecError::invalid(format!(
                "field '{}' expects text, got a list",
                spec.name
            )));
        }
    };
    let trimmed = text.trim();
    Ok((!trimmed.is_empty()).then(|| FieldValue::Text(trimmed.to_owned())))
}

fn normalize_integer(spec: &FieldSpec, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    match value {
        FieldValue::Integer(number) => Ok(Some(FieldValue::Integer(number))),
        FieldValue::Text(text) if text.trim().is_empty() => Ok(None),
        FieldValue::Text(text) => text
            .trim()
            .parse::<i64>()
            .map(|number| Some(FieldValue::Integer(number)))
            .map_err(|_| {
                PlecError::invalid(format!(
                    "field '{}' expects an integer, got '{text}'",
                    spec.name
                ))
            }),
        FieldValue::List(_) => Err(PlecError::invalid(format!(
            "field '{}' expects an integer, got a list",
            spec.name
        ))),
    }
}

fn normalize_list(_spec: &FieldSpec, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let items = match value {
        FieldValue::List(items) => items,
        FieldValue::Text(text) => vec![text],
        FieldValue::Integer(number) => vec![number.to_string()],
    };
    let cleaned = clean_list(items);
    Ok((!cleaned.is_empty()).then_some(FieldValue::List(cleaned)))
}

fn normalize_choice(spec: &FieldSpec, value: FieldValue) -> PlecResult<Option<FieldValue>> {
    let text = match value {
        FieldValue::Text(text) => text.trim().to_lowercase(),
        _ => {
            return Err(PlecError::invalid(format!(
                "field '{}' expects one of: {}",
                spec.name,
                spec.choices.join(", ")
            )));
        }
    };
    if text.is_empty() {
        return Ok(spec
            .default_choice
            .map(|choice| FieldValue::Text(choice.to_owned())));
    }
    if spec.choices.contains(&text.as_str()) {
        Ok(Some(FieldValue::Text(text)))
    } else {
        Err(PlecError::invalid(format!(
            "field '{}' must be one of: {}, got '{text}'",
            spec.name,
            spec.choices.join(", ")
        )))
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

pub fn apply_default_choices(object_type: ObjectType, fields: &mut FieldMap) {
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

    #[test]
    fn choice_is_validated_against_allowed_values() {
        let accepted = normalize_field(
            ObjectType::Paper,
            "stance",
            FieldValue::Text("Supports".into()),
        );
        assert_eq!(accepted, Ok(Some(FieldValue::Text("supports".into()))));
        let rejected = normalize_field(
            ObjectType::Paper,
            "stance",
            FieldValue::Text("maybe".into()),
        );
        assert!(matches!(rejected, Err(PlecError::InvalidArgument(_))));
    }

    #[test]
    fn empty_choice_falls_back_to_default_or_none() {
        let status = normalize_field(ObjectType::Idea, "status", FieldValue::Text(String::new()));
        assert_eq!(status, Ok(Some(FieldValue::Text("raw".into()))));
        let stage = normalize_field(
            ObjectType::Idea,
            "pipeline_stage",
            FieldValue::Text(String::new()),
        );
        assert_eq!(stage, Ok(None));
    }

    #[test]
    fn unknown_field_is_rejected_with_known_names() {
        let error = normalize_field(ObjectType::Concept, "year", FieldValue::Integer(2024))
            .expect_err("year is not a concept field");
        assert!(error.to_string().contains("aliases"));
    }

    #[test]
    fn list_is_trimmed_and_deduplicated() {
        let value = FieldValue::List(vec![" a ".into(), "b".into(), "a".into(), " ".into()]);
        let normalized = normalize_field(ObjectType::Paper, "authors", value);
        assert_eq!(
            normalized,
            Ok(Some(FieldValue::List(vec!["a".into(), "b".into()])))
        );
    }

    #[test]
    fn integer_accepts_numeric_text() {
        let normalized =
            normalize_field(ObjectType::Paper, "year", FieldValue::Text("2023".into()));
        assert_eq!(normalized, Ok(Some(FieldValue::Integer(2023))));
    }

    #[test]
    fn pipeline_stage_is_shown_only_when_a_file_has_one() {
        let placements: Vec<(&str, FieldPlacement)> = field_specs(ObjectType::Idea)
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
            field_specs(ObjectType::Paper)
                .iter()
                .all(|spec| spec.placement == FieldPlacement::Property)
        );
    }

    #[test]
    fn a_direction_description_belongs_in_the_body() {
        let description = field_spec(ObjectType::Direction, "description").expect("description");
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
        apply_default_choices(ObjectType::Paper, &mut fields);
        assert_eq!(fields["status"], FieldValue::Text("read".into()));
        assert_eq!(fields["stance"], FieldValue::Text("unknown".into()));
    }
}
