use serde::{Deserialize, Serialize};

use crate::board::{
    Canvas, CanvasNode, PIPELINE_STAGE_LABELS, Rect, SECTION_GAP, SECTION_HEIGHT, SECTION_WIDTH,
};
use crate::model::{FieldMap, FieldValue, ObjectType};

pub const PIPELINE_BOARD: &str = "Pipeline";
pub const HYPOTHESIS_BOARD: &str = "Hypothesis";
const HYPOTHESIS_CARD_WIDTH: i64 = 420;
const HYPOTHESIS_CARD_HEIGHT: i64 = 260;
const ARGUMENT_SECTION_WIDTH: i64 = 680;
const COLOR_AGAINST: &str = "1";
const COLOR_FOR: &str = "4";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Language {
    English,
    Russian,
}

impl Language {
    pub fn from_locale(locale: &str) -> Self {
        if locale.trim().to_lowercase().starts_with("ru") {
            Language::Russian
        } else {
            Language::English
        }
    }

    pub fn system() -> Self {
        sys_locale::get_locale().map_or(Language::English, |locale| Self::from_locale(&locale))
    }

    pub fn code(self) -> &'static str {
        match self {
            Language::English => "en",
            Language::Russian => "ru",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct SeedObject {
    pub object_type: ObjectType,
    pub title: String,
    pub fields: FieldMap,
    pub body: String,
}

const DIRECTIONS: [(&str, &str, &str); 7] = [
    (
        "AI Homogenization",
        "How widespread use of the same AI models narrows the range of ideas, styles and solutions people produce.",
        "Как массовое использование одних и тех же AI-моделей сужает разнообразие идей, стилей и решений у людей.",
    ),
    (
        "Mode Collapse",
        "Why generative models drift toward a few typical outputs and lose rare but valid modes of the data.",
        "Почему генеративные модели скатываются к нескольким типичным ответам и теряют редкие, но верные моды данных.",
    ),
    (
        "Pluralistic Alignment",
        "Aligning AI with many value systems and perspectives at once instead of a single averaged preference.",
        "Согласование AI сразу со многими системами ценностей и точками зрения вместо одного усреднённого предпочтения.",
    ),
    (
        "Data Attribution",
        "Tracing model behavior back to the training examples and contributors that shaped it.",
        "Как проследить поведение модели до обучающих примеров и людей, которые на него повлияли.",
    ),
    (
        "Active Learning",
        "Choosing which data to collect or label next so that each new example teaches the model the most.",
        "Как выбирать, какие данные собирать или размечать дальше, чтобы каждый новый пример давал модели максимум.",
    ),
    (
        "Information Theory",
        "Entropy, mutual information and coding as tools for measuring diversity and what data actually adds.",
        "Энтропия, взаимная информация и кодирование как инструменты измерения разнообразия и вклада данных.",
    ),
    (
        "Generalization",
        "How models perform on unfamiliar tasks and distributions, and what in the data makes that possible.",
        "Как модели справляются с незнакомыми задачами и распределениями и что в данных делает это возможным.",
    ),
];

const HYPOTHESIS_ENGLISH: &str = "Targeted collection of missing human strategies and preservation of heterogeneous preferences in training data can make AI models more diverse, more adaptable and better at solving unfamiliar tasks than standard data collection methods at comparable cost.";
const HYPOTHESIS_RUSSIAN: &str = "Целенаправленный сбор недостающих человеческих стратегий и сохранение неоднородных предпочтений в обучающих данных могут повысить разнообразие, адаптивность и способность AI-моделей решать незнакомые задачи эффективнее стандартных методов сбора данных при сопоставимых затратах.";

pub fn direction_seeds(language: Language) -> Vec<SeedObject> {
    DIRECTIONS
        .iter()
        .map(|(title, english, russian)| {
            let description = match language {
                Language::English => english,
                Language::Russian => russian,
            };
            let mut fields = FieldMap::new();
            fields.insert(
                "description".to_owned(),
                FieldValue::Text((*description).to_owned()),
            );
            SeedObject {
                object_type: ObjectType::Direction,
                title: (*title).to_owned(),
                fields,
                body: String::new(),
            }
        })
        .collect()
}

pub fn hypothesis_seed(language: Language) -> SeedObject {
    let (title, body) = match language {
        Language::English => ("Main hypothesis", HYPOTHESIS_ENGLISH),
        Language::Russian => ("Главная гипотеза", HYPOTHESIS_RUSSIAN),
    };
    let mut fields = FieldMap::new();
    fields.insert(
        "status".to_owned(),
        FieldValue::Text("developing".to_owned()),
    );
    SeedObject {
        object_type: ObjectType::Idea,
        title: title.to_owned(),
        fields,
        body: format!("{body}\n"),
    }
}

pub fn stage_label(stage: &str, language: Language) -> Option<&'static str> {
    PIPELINE_STAGE_LABELS
        .iter()
        .find(|(key, _, _)| *key == stage)
        .map(|(_, english, russian)| match language {
            Language::English => *english,
            Language::Russian => *russian,
        })
}

pub fn pipeline_canvas(language: Language) -> Canvas {
    let mut canvas = Canvas::default();
    let mut previous: Option<String> = None;
    for (position, (stage, _, _)) in PIPELINE_STAGE_LABELS.iter().enumerate() {
        let rect = Rect {
            x: position as i64 * (SECTION_WIDTH + SECTION_GAP),
            y: 0,
            width: SECTION_WIDTH,
            height: SECTION_HEIGHT,
        };
        let label = stage_label(stage, language).unwrap_or(stage);
        let mut section = CanvasNode::section(label, rect);
        section.plura_stage = Some((*stage).to_owned());
        let section_id = section.id.clone();
        canvas.nodes.push(section);
        if let Some(previous) = previous.replace(section_id.clone()) {
            let _ = canvas.connect(&previous, &section_id, None);
        }
    }
    canvas
}

pub fn hypothesis_canvas(language: Language, hypothesis_path: &str, hypothesis_id: &str) -> Canvas {
    let (label_for, label_against) = match language {
        Language::English => ("For", "Against"),
        Language::Russian => ("За", "Против"),
    };
    let mut canvas = Canvas::default();
    let mut card = CanvasNode::file_card(
        hypothesis_path,
        hypothesis_id,
        -HYPOTHESIS_CARD_WIDTH / 2,
        -HYPOTHESIS_CARD_HEIGHT / 2,
    );
    card.width = HYPOTHESIS_CARD_WIDTH;
    card.height = HYPOTHESIS_CARD_HEIGHT;
    let section_top = -SECTION_HEIGHT / 2;
    let offset = HYPOTHESIS_CARD_WIDTH / 2 + SECTION_GAP;
    let mut section_for = CanvasNode::section(
        label_for,
        Rect {
            x: -offset - ARGUMENT_SECTION_WIDTH,
            y: section_top,
            width: ARGUMENT_SECTION_WIDTH,
            height: SECTION_HEIGHT,
        },
    );
    section_for.color = Some(COLOR_FOR.to_owned());
    let mut section_against = CanvasNode::section(
        label_against,
        Rect {
            x: offset,
            y: section_top,
            width: ARGUMENT_SECTION_WIDTH,
            height: SECTION_HEIGHT,
        },
    );
    section_against.color = Some(COLOR_AGAINST.to_owned());
    canvas.nodes.push(section_for);
    canvas.nodes.push(section_against);
    canvas.nodes.push(card);
    canvas
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::board::{parse_canvas, render_canvas, validate_canvas};

    #[test]
    fn language_is_detected_from_locale() {
        assert_eq!(Language::from_locale("ru-KZ"), Language::Russian);
        assert_eq!(Language::from_locale("RU"), Language::Russian);
        assert_eq!(Language::from_locale("en-KZ"), Language::English);
        assert_eq!(Language::from_locale("de-DE"), Language::English);
    }

    #[test]
    fn seven_directions_have_descriptions_in_both_languages() {
        for language in [Language::English, Language::Russian] {
            let directions = direction_seeds(language);
            assert_eq!(directions.len(), 7);
            assert!(directions.iter().all(|direction| {
                direction.fields["description"]
                    .as_text()
                    .is_some_and(|text| text.len() > 20)
            }));
        }
        let english = direction_seeds(Language::English);
        let russian = direction_seeds(Language::Russian);
        assert_ne!(english[0].fields, russian[0].fields);
        assert_eq!(english[0].title, russian[0].title);
    }

    #[test]
    fn pipeline_has_five_connected_sections_left_to_right() {
        let canvas = pipeline_canvas(Language::Russian);
        assert_eq!(canvas.nodes.len(), 5);
        assert_eq!(canvas.edges.len(), 4);
        assert_eq!(canvas.nodes[0].label.as_deref(), Some("Диагностика"));
        assert_eq!(canvas.nodes[4].label.as_deref(), Some("Измерение"));
        assert!(
            canvas
                .nodes
                .windows(2)
                .all(|pair| pair[0].x + pair[0].width < pair[1].x)
        );
        for (edge, pair) in canvas.edges.iter().zip(canvas.nodes.windows(2)) {
            assert_eq!(edge.from_node, pair[0].id);
            assert_eq!(edge.to_node, pair[1].id);
        }
        assert_eq!(validate_canvas(&canvas), Vec::<String>::new());
    }

    #[test]
    fn hypothesis_board_centers_the_card_between_two_sections() {
        let canvas = hypothesis_canvas(Language::English, "Ideas/Main hypothesis.md", "idea-id");
        assert_eq!(validate_canvas(&canvas), Vec::<String>::new());
        let card = canvas
            .nodes
            .iter()
            .find(|node| !node.is_group())
            .expect("card");
        assert_eq!(card.center(), (0, 0));
        assert_eq!(card.file.as_deref(), Some("Ideas/Main hypothesis.md"));
        let labels: Vec<&str> = canvas
            .sections()
            .filter_map(|section| section.label.as_deref())
            .collect();
        assert_eq!(labels, vec!["For", "Against"]);
        assert!(canvas.section_containing(card).is_none());
        let reparsed = parse_canvas(&render_canvas(&canvas).expect("render")).expect("parse");
        assert_eq!(reparsed, canvas);
    }
}
