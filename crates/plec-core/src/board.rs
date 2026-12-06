use std::collections::HashSet;

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value};

use crate::error::{PlecError, PlecResult};
use crate::links::normalize_key;

pub const NODE_TEXT: &str = "text";
pub const NODE_FILE: &str = "file";
pub const NODE_LINK: &str = "link";
pub const NODE_GROUP: &str = "group";
pub const OBJECT_CARD_WIDTH: i64 = 300;
pub const OBJECT_CARD_HEIGHT: i64 = 130;
pub const TEXT_CARD_WIDTH: i64 = 260;
pub const TEXT_CARD_HEIGHT: i64 = 120;
pub const SECTION_WIDTH: i64 = 380;
pub const SECTION_HEIGHT: i64 = 640;
pub const SECTION_GAP: i64 = 100;
pub const SECTION_PADDING: i64 = 24;
pub const CARD_GAP: i64 = 16;
const SIDES: [&str; 4] = ["top", "right", "bottom", "left"];
const ENDS: [&str; 2] = ["none", "arrow"];
const BACKGROUND_STYLES: [&str; 3] = ["cover", "ratio", "repeat"];
const LEGACY_OBJECT_ID_KEY: &str = "pluraObjectId";
const LEGACY_STAGE_KEY: &str = "pluraStage";

pub const PIPELINE_STAGE_LABELS: [(&str, &str, &str); 5] = [
    ("diagnose", "Diagnosis", "Диагностика"),
    ("gaps", "Gap discovery", "Обнаружение пробелов"),
    ("collect", "Data collection", "Сбор данных"),
    ("train", "Training", "Обучение"),
    ("measure", "Measurement", "Измерение"),
];

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Canvas {
    #[serde(default)]
    pub nodes: Vec<CanvasNode>,
    #[serde(default)]
    pub edges: Vec<CanvasEdge>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CanvasNode {
    pub id: String,
    #[serde(rename = "type")]
    pub node_type: String,
    #[serde(deserialize_with = "lenient_integer")]
    pub x: i64,
    #[serde(deserialize_with = "lenient_integer")]
    pub y: i64,
    #[serde(deserialize_with = "lenient_integer")]
    pub width: i64,
    #[serde(deserialize_with = "lenient_integer")]
    pub height: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subpath: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub background: Option<String>,
    #[serde(
        default,
        rename = "backgroundStyle",
        skip_serializing_if = "Option::is_none"
    )]
    pub background_style: Option<String>,
    #[serde(
        default,
        rename = "plecObjectId",
        skip_serializing_if = "Option::is_none"
    )]
    pub plec_object_id: Option<String>,
    #[serde(default, rename = "plecStage", skip_serializing_if = "Option::is_none")]
    pub plec_stage: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CanvasEdge {
    pub id: String,
    #[serde(rename = "fromNode")]
    pub from_node: String,
    #[serde(default, rename = "fromSide", skip_serializing_if = "Option::is_none")]
    pub from_side: Option<String>,
    #[serde(default, rename = "fromEnd", skip_serializing_if = "Option::is_none")]
    pub from_end: Option<String>,
    #[serde(rename = "toNode")]
    pub to_node: String,
    #[serde(default, rename = "toSide", skip_serializing_if = "Option::is_none")]
    pub to_side: Option<String>,
    #[serde(default, rename = "toEnd", skip_serializing_if = "Option::is_none")]
    pub to_end: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rect {
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
}

impl Rect {
    pub fn right(&self) -> i64 {
        self.x + self.width
    }

    pub fn bottom(&self) -> i64 {
        self.y + self.height
    }

    pub fn intersects(&self, other: &Rect) -> bool {
        self.x < other.right()
            && other.x < self.right()
            && self.y < other.bottom()
            && other.y < self.bottom()
    }

    pub fn contains_point(&self, x: i64, y: i64) -> bool {
        x >= self.x && x <= self.right() && y >= self.y && y <= self.bottom()
    }

    pub fn inflated(&self, margin: i64) -> Rect {
        Rect {
            x: self.x - margin,
            y: self.y - margin,
            width: self.width + margin * 2,
            height: self.height + margin * 2,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Slot {
    pub x: i64,
    pub y: i64,
    pub grown_section_height: Option<i64>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NodeMove {
    pub x: Option<i64>,
    pub y: Option<i64>,
    pub width: Option<i64>,
    pub height: Option<i64>,
}

fn lenient_integer<'de, D>(deserializer: D) -> Result<i64, D::Error>
where
    D: Deserializer<'de>,
{
    f64::deserialize(deserializer).map(|number| number.round() as i64)
}

pub fn new_element_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..16].to_owned()
}

pub fn parse_canvas(text: &str) -> PlecResult<Canvas> {
    if text.trim().is_empty() {
        return Ok(Canvas::default());
    }
    let mut canvas: Canvas = serde_json::from_str(text)
        .map_err(|error| PlecError::Parse(format!("invalid canvas file: {error}")))?;
    for node in &mut canvas.nodes {
        node.adopt_legacy_keys();
    }
    Ok(canvas)
}

pub fn render_canvas(canvas: &Canvas) -> PlecResult<String> {
    let mut buffer = Vec::new();
    let formatter = serde_json::ser::PrettyFormatter::with_indent(b"\t");
    let mut serializer = serde_json::Serializer::with_formatter(&mut buffer, formatter);
    canvas.serialize(&mut serializer)?;
    buffer.push(b'\n');
    String::from_utf8(buffer).map_err(|error| PlecError::Parse(error.to_string()))
}

pub fn stage_for_section_name(name_key: &str) -> Option<&'static str> {
    PIPELINE_STAGE_LABELS
        .iter()
        .find(|(stage, english, russian)| {
            *stage == name_key
                || normalize_key(english) == name_key
                || normalize_key(russian) == name_key
        })
        .map(|(stage, _, _)| *stage)
}

fn legacy_text(extra: &mut Map<String, Value>, key: &str) -> Option<String> {
    match extra.shift_remove(key)? {
        Value::String(text) => Some(text),
        _ => None,
    }
}

impl CanvasNode {
    fn adopt_legacy_keys(&mut self) {
        let object_id = legacy_text(&mut self.extra, LEGACY_OBJECT_ID_KEY);
        let stage = legacy_text(&mut self.extra, LEGACY_STAGE_KEY);
        if self.plec_object_id.is_none() {
            self.plec_object_id = object_id;
        }
        if self.plec_stage.is_none() {
            self.plec_stage = stage;
        }
    }

    pub fn rect(&self) -> Rect {
        Rect {
            x: self.x,
            y: self.y,
            width: self.width,
            height: self.height,
        }
    }

    pub fn is_group(&self) -> bool {
        self.node_type == NODE_GROUP
    }

    pub fn center(&self) -> (i64, i64) {
        (self.x + self.width / 2, self.y + self.height / 2)
    }

    pub fn file_card(file: &str, object_id: &str, x: i64, y: i64) -> Self {
        Self {
            id: new_element_id(),
            node_type: NODE_FILE.to_owned(),
            x,
            y,
            width: OBJECT_CARD_WIDTH,
            height: OBJECT_CARD_HEIGHT,
            file: Some(file.to_owned()),
            plec_object_id: Some(object_id.to_owned()),
            ..Self::default()
        }
    }

    pub fn text_card(text: &str, x: i64, y: i64) -> Self {
        Self {
            id: new_element_id(),
            node_type: NODE_TEXT.to_owned(),
            x,
            y,
            width: TEXT_CARD_WIDTH,
            height: TEXT_CARD_HEIGHT,
            text: Some(text.to_owned()),
            ..Self::default()
        }
    }

    pub fn section(label: &str, rect: Rect) -> Self {
        Self {
            id: new_element_id(),
            node_type: NODE_GROUP.to_owned(),
            x: rect.x,
            y: rect.y,
            width: rect.width,
            height: rect.height,
            label: Some(label.to_owned()),
            ..Self::default()
        }
    }
}

impl CanvasEdge {
    pub fn arrow(from_node: &str, to_node: &str, label: Option<&str>) -> Self {
        Self {
            id: new_element_id(),
            from_node: from_node.to_owned(),
            to_node: to_node.to_owned(),
            label: label
                .map(str::trim)
                .filter(|label| !label.is_empty())
                .map(str::to_owned),
            ..Self::default()
        }
    }
}

impl Canvas {
    pub fn node(&self, id: &str) -> Option<&CanvasNode> {
        self.nodes.iter().find(|node| node.id == id)
    }

    pub fn node_mut(&mut self, id: &str) -> Option<&mut CanvasNode> {
        self.nodes.iter_mut().find(|node| node.id == id)
    }

    pub fn sections(&self) -> impl Iterator<Item = &CanvasNode> {
        self.nodes.iter().filter(|node| node.is_group())
    }

    pub fn find_section(&self, reference: &str) -> Option<&CanvasNode> {
        let key = normalize_key(reference);
        let stage = stage_for_section_name(&key);
        self.sections()
            .find(|section| section.id == reference)
            .or_else(|| {
                self.sections().find(|section| {
                    section
                        .label
                        .as_deref()
                        .is_some_and(|label| normalize_key(label) == key)
                })
            })
            .or_else(|| {
                self.sections()
                    .find(|section| stage.is_some() && section.plec_stage.as_deref() == stage)
            })
    }

    pub fn section_containing(&self, node: &CanvasNode) -> Option<&CanvasNode> {
        let (center_x, center_y) = node.center();
        self.sections()
            .filter(|section| section.id != node.id)
            .filter(|section| section.rect().contains_point(center_x, center_y))
            .filter(|section| !node.is_group() || is_larger(section, node))
            .min_by_key(|section| section.width * section.height)
    }

    pub fn members_of(&self, section_id: &str) -> Vec<String> {
        let Some(section) = self.node(section_id) else {
            return Vec::new();
        };
        self.nodes
            .iter()
            .filter(|node| node.id != section.id)
            .filter(|node| {
                let (center_x, center_y) = node.center();
                section.rect().contains_point(center_x, center_y)
            })
            .filter(|node| !node.is_group() || is_larger(section, node))
            .map(|node| node.id.clone())
            .collect()
    }

    pub fn bounds(&self) -> Option<Rect> {
        let left = self.nodes.iter().map(|node| node.x).min()?;
        let top = self.nodes.iter().map(|node| node.y).min()?;
        let right = self.nodes.iter().map(|node| node.x + node.width).max()?;
        let bottom = self.nodes.iter().map(|node| node.y + node.height).max()?;
        Some(Rect {
            x: left,
            y: top,
            width: right - left,
            height: bottom - top,
        })
    }

    fn obstacles_inside(&self, section_id: &str) -> Vec<Rect> {
        let nested = self.members_of(section_id);
        self.nodes
            .iter()
            .filter(|node| node.id != section_id)
            .filter(|node| !node.is_group() || nested.contains(&node.id))
            .map(CanvasNode::rect)
            .collect()
    }

    pub fn free_slot_in_section(&self, section_id: &str, width: i64, height: i64) -> Option<Slot> {
        let section = self.node(section_id)?;
        let obstacles = self.obstacles_inside(section_id);
        let left = section.x + SECTION_PADDING;
        let top = section.y + SECTION_PADDING;
        let usable_right = section.x + section.width - SECTION_PADDING;
        let column_step = width + CARD_GAP;
        let row_step = height + CARD_GAP;
        let columns = ((usable_right - left + CARD_GAP) / column_step).max(1);
        let lowest_member = self
            .members_of(section_id)
            .iter()
            .filter_map(|id| self.node(id))
            .map(|node| node.y + node.height)
            .max()
            .unwrap_or(top);
        let rows = ((lowest_member - top) / row_step + 2).max(1);
        for row in 0..rows {
            for column in 0..columns {
                let candidate = Rect {
                    x: left + column * column_step,
                    y: top + row * row_step,
                    width,
                    height,
                };
                if fits(&candidate, &obstacles) {
                    let needed_bottom = candidate.bottom() + SECTION_PADDING;
                    let grown = (needed_bottom > section.y + section.height)
                        .then_some(needed_bottom - section.y);
                    return Some(Slot {
                        x: candidate.x,
                        y: candidate.y,
                        grown_section_height: grown,
                    });
                }
            }
        }
        let fallback_y = lowest_member + CARD_GAP;
        Some(Slot {
            x: left,
            y: fallback_y,
            grown_section_height: Some(fallback_y + height + SECTION_PADDING - section.y),
        })
    }

    pub fn free_slot_outside_sections(&self, width: i64, height: i64) -> Slot {
        let Some(bounds) = self.bounds() else {
            return Slot {
                x: 0,
                y: 0,
                grown_section_height: None,
            };
        };
        let obstacles: Vec<Rect> = self.nodes.iter().map(CanvasNode::rect).collect();
        let top = bounds.bottom() + SECTION_GAP;
        let column_step = width + CARD_GAP;
        let columns = (bounds.width / column_step).max(1);
        let candidate = (0i64..)
            .flat_map(|row| {
                (0..columns).map(move |column| Rect {
                    x: bounds.x + column * column_step,
                    y: top + row * (height + CARD_GAP),
                    width,
                    height,
                })
            })
            .find(|candidate| fits(candidate, &obstacles));
        Slot {
            x: candidate.map_or(bounds.x, |rect| rect.x),
            y: candidate.map_or(top, |rect| rect.y),
            grown_section_height: None,
        }
    }

    pub fn place_in_section(&mut self, mut node: CanvasNode, section_id: &str) -> Option<String> {
        let slot = self.free_slot_in_section(section_id, node.width, node.height)?;
        node.x = slot.x;
        node.y = slot.y;
        if let Some(height) = slot.grown_section_height
            && let Some(section) = self.node_mut(section_id)
        {
            section.height = height;
        }
        let id = node.id.clone();
        self.nodes.push(node);
        Some(id)
    }

    pub fn place_outside_sections(&mut self, mut node: CanvasNode) -> String {
        let slot = self.free_slot_outside_sections(node.width, node.height);
        node.x = slot.x;
        node.y = slot.y;
        let id = node.id.clone();
        self.nodes.push(node);
        id
    }

    pub fn append_section(&mut self, label: &str) -> String {
        let rect = match self.bounds() {
            Some(bounds) => Rect {
                x: bounds.right() + SECTION_GAP,
                y: bounds.y,
                width: SECTION_WIDTH,
                height: SECTION_HEIGHT,
            },
            None => Rect {
                x: 0,
                y: 0,
                width: SECTION_WIDTH,
                height: SECTION_HEIGHT,
            },
        };
        let section = CanvasNode::section(label, rect);
        let id = section.id.clone();
        self.nodes.push(section);
        id
    }

    pub fn connect(
        &mut self,
        from_node: &str,
        to_node: &str,
        label: Option<&str>,
    ) -> PlecResult<CanvasEdge> {
        for id in [from_node, to_node] {
            if self.node(id).is_none() {
                return Err(PlecError::not_found(format!("board item '{id}'")));
            }
        }
        if from_node == to_node {
            return Err(PlecError::invalid(
                "an arrow needs two different board items",
            ));
        }
        let mut edge = CanvasEdge::arrow(from_node, to_node, label);
        let (from_side, to_side) = self.facing_sides(from_node, to_node);
        edge.from_side = Some(from_side.to_owned());
        edge.to_side = Some(to_side.to_owned());
        self.edges.push(edge.clone());
        Ok(edge)
    }

    fn facing_sides(&self, from_node: &str, to_node: &str) -> (&'static str, &'static str) {
        let (Some(from), Some(to)) = (self.node(from_node), self.node(to_node)) else {
            return ("right", "left");
        };
        let (from_x, from_y) = from.center();
        let (to_x, to_y) = to.center();
        let horizontal = (to_x - from_x).abs() >= (to_y - from_y).abs();
        match (horizontal, to_x >= from_x, to_y >= from_y) {
            (true, true, _) => ("right", "left"),
            (true, false, _) => ("left", "right"),
            (false, _, true) => ("bottom", "top"),
            (false, _, false) => ("top", "bottom"),
        }
    }

    pub fn move_node(&mut self, id: &str, change: NodeMove, carry_members: bool) -> PlecResult<()> {
        let node = self
            .node(id)
            .ok_or_else(|| PlecError::not_found(format!("board item '{id}'")))?;
        if change.width.is_some_and(|width| width <= 0)
            || change.height.is_some_and(|height| height <= 0)
        {
            return Err(PlecError::invalid("width and height must be positive"));
        }
        let delta_x = change.x.map_or(0, |x| x - node.x);
        let delta_y = change.y.map_or(0, |y| y - node.y);
        let members = if carry_members && node.is_group() && (delta_x != 0 || delta_y != 0) {
            self.members_of(id)
        } else {
            Vec::new()
        };
        for member in members {
            if let Some(member) = self.node_mut(&member) {
                member.x += delta_x;
                member.y += delta_y;
            }
        }
        if let Some(node) = self.node_mut(id) {
            node.x += delta_x;
            node.y += delta_y;
            node.width = change.width.unwrap_or(node.width);
            node.height = change.height.unwrap_or(node.height);
        }
        Ok(())
    }

    pub fn remove_items(&mut self, ids: &[String]) -> usize {
        let wanted: HashSet<&str> = ids.iter().map(String::as_str).collect();
        let is_wanted_node = |node: &CanvasNode| wanted.contains(node.id.as_str());
        let is_wanted_edge = |edge: &CanvasEdge| wanted.contains(edge.id.as_str());
        let removed = self
            .nodes
            .iter()
            .filter(|node| is_wanted_node(node))
            .count()
            + self
                .edges
                .iter()
                .filter(|edge| is_wanted_edge(edge))
                .count();
        self.nodes.retain(|node| !is_wanted_node(node));
        let remaining: HashSet<String> = self.nodes.iter().map(|node| node.id.clone()).collect();
        self.edges.retain(|edge| {
            !is_wanted_edge(edge)
                && remaining.contains(&edge.from_node)
                && remaining.contains(&edge.to_node)
        });
        removed
    }
}

fn fits(candidate: &Rect, obstacles: &[Rect]) -> bool {
    let padded = candidate.inflated(CARD_GAP / 2);
    obstacles
        .iter()
        .all(|obstacle| !padded.intersects(obstacle))
}

fn is_larger(section: &CanvasNode, other: &CanvasNode) -> bool {
    section.width * section.height > other.width * other.height
}

pub fn validate_canvas(canvas: &Canvas) -> Vec<String> {
    let mut problems = Vec::new();
    let mut node_ids = HashSet::new();
    for node in &canvas.nodes {
        if node.id.is_empty() {
            problems.push("node without id".to_owned());
        }
        if !node_ids.insert(node.id.as_str()) {
            problems.push(format!("duplicate node id '{}'", node.id));
        }
        let missing = match node.node_type.as_str() {
            NODE_TEXT => node.text.is_none().then_some("text"),
            NODE_FILE => node.file.is_none().then_some("file"),
            NODE_LINK => node.url.is_none().then_some("url"),
            NODE_GROUP => None,
            other => {
                problems.push(format!("node '{}' has unknown type '{other}'", node.id));
                None
            }
        };
        if let Some(missing) = missing {
            problems.push(format!("node '{}' lacks required '{missing}'", node.id));
        }
        if node.width < 0 || node.height < 0 {
            problems.push(format!("node '{}' has negative size", node.id));
        }
        if let Some(color) = &node.color
            && !is_valid_color(color)
        {
            problems.push(format!("node '{}' has invalid color '{color}'", node.id));
        }
        if let Some(style) = &node.background_style
            && !BACKGROUND_STYLES.contains(&style.as_str())
        {
            problems.push(format!(
                "node '{}' has invalid backgroundStyle '{style}'",
                node.id
            ));
        }
    }
    let mut edge_ids = HashSet::new();
    for edge in &canvas.edges {
        if edge.id.is_empty() || !edge_ids.insert(edge.id.as_str()) {
            problems.push(format!("missing or duplicate edge id '{}'", edge.id));
        }
        for endpoint in [&edge.from_node, &edge.to_node] {
            if !node_ids.contains(endpoint.as_str()) {
                problems.push(format!(
                    "edge '{}' points to missing node '{endpoint}'",
                    edge.id
                ));
            }
        }
        for side in [&edge.from_side, &edge.to_side].into_iter().flatten() {
            if !SIDES.contains(&side.as_str()) {
                problems.push(format!("edge '{}' has invalid side '{side}'", edge.id));
            }
        }
        for end in [&edge.from_end, &edge.to_end].into_iter().flatten() {
            if !ENDS.contains(&end.as_str()) {
                problems.push(format!("edge '{}' has invalid end '{end}'", edge.id));
            }
        }
        if let Some(color) = &edge.color
            && !is_valid_color(color)
        {
            problems.push(format!("edge '{}' has invalid color '{color}'", edge.id));
        }
    }
    problems
}

fn is_valid_color(color: &str) -> bool {
    let preset = matches!(color, "1" | "2" | "3" | "4" | "5" | "6");
    let hex = color.len() == 7
        && color.starts_with('#')
        && color[1..]
            .chars()
            .all(|character| character.is_ascii_hexdigit());
    preset || hex
}

#[cfg(test)]
mod tests {
    use super::*;

    const OBSIDIAN_SAMPLE: &str = r##"{
	"nodes":[
		{"id":"a1","type":"text","text":"Hello","x":-120,"y":-40.6,"width":250,"height":60,"color":"3"},
		{"id":"b2","type":"file","file":"Papers/Mode Collapse.md","x":200,"y":0,"width":400,"height":400,"subpath":"#Notes"},
		{"id":"c3","type":"link","url":"https://arxiv.org","x":0,"y":500,"width":300,"height":200},
		{"id":"g4","type":"group","label":"Stage","x":-200,"y":-100,"width":900,"height":900,"background":"Attachments/bg.png","backgroundStyle":"cover","styleAttributes":{"border":"dashed"}}
	],
	"edges":[
		{"id":"e1","fromNode":"a1","fromSide":"right","toNode":"b2","toSide":"left","toEnd":"arrow","label":"leads to","color":"#ff0000"}
	],
	"metadata":{"version":"1.0-1.0"}
}"##;

    #[test]
    fn canvas_round_trips_with_unknown_fields() {
        let canvas = parse_canvas(OBSIDIAN_SAMPLE).expect("parse");
        assert_eq!(canvas.nodes[0].y, -41);
        assert!(canvas.nodes[3].extra.contains_key("styleAttributes"));
        assert!(canvas.extra.contains_key("metadata"));
        let rendered = render_canvas(&canvas).expect("render");
        let reparsed = parse_canvas(&rendered).expect("reparse");
        assert_eq!(reparsed, canvas);
        assert_eq!(render_canvas(&reparsed).expect("render again"), rendered);
    }

    #[test]
    fn rendered_canvas_is_plain_json_canvas() {
        let mut canvas = Canvas::default();
        let card = CanvasNode::file_card("Ideas/Main.md", "id-1", 10, 20);
        let card_id = card.id.clone();
        canvas.nodes.push(card);
        let value: Value =
            serde_json::from_str(&render_canvas(&canvas).expect("render")).expect("json");
        let node = &value["nodes"][0];
        assert_eq!(node["id"], card_id.as_str());
        assert_eq!(node["type"], "file");
        assert_eq!(node["file"], "Ideas/Main.md");
        assert_eq!(node["plecObjectId"], "id-1");
        assert_eq!(node["x"], 10);
        assert!(node.get("text").is_none());
        assert_eq!(value["edges"], Value::Array(Vec::new()));
    }

    #[test]
    fn boards_from_before_the_rename_are_read_and_saved_with_the_new_names() {
        let written_by_plura = r#"{"nodes":[
            {"id":"c1","type":"file","file":"Ideas/Main.md","x":0,"y":0,"width":300,"height":130,"pluraObjectId":"id-1"},
            {"id":"s1","type":"group","label":"First stage","x":0,"y":0,"width":380,"height":640,"pluraStage":"diagnose"}
        ],"edges":[]}"#;
        let canvas = parse_canvas(written_by_plura).expect("parse");
        assert_eq!(canvas.nodes[0].plec_object_id.as_deref(), Some("id-1"));
        assert_eq!(canvas.nodes[1].plec_stage.as_deref(), Some("diagnose"));
        assert!(canvas.nodes.iter().all(|node| node.extra.is_empty()));
        assert_eq!(
            canvas.find_section("diagnose").map(|section| &section.id),
            Some(&"s1".to_owned())
        );

        let rendered = render_canvas(&canvas).expect("render");
        assert!(!rendered.contains("plura"), "{rendered}");
        let value: Value = serde_json::from_str(&rendered).expect("json");
        assert_eq!(value["nodes"][0]["plecObjectId"], "id-1");
        assert_eq!(value["nodes"][1]["plecStage"], "diagnose");
        assert_eq!(parse_canvas(&rendered).expect("reparse"), canvas);
    }

    #[test]
    fn a_board_carrying_both_names_prefers_the_new_one() {
        let synced_from_an_older_copy = r#"{"nodes":[
            {"id":"c1","type":"file","file":"Ideas/Main.md","x":0,"y":0,"width":300,"height":130,"plecObjectId":"new","pluraObjectId":"old"},
            {"id":"s1","type":"group","label":"Stage","x":0,"y":0,"width":380,"height":640,"pluraStage":"gaps","plecStage":"collect"},
            {"id":"c2","type":"file","file":"Ideas/Other.md","x":0,"y":0,"width":300,"height":130,"pluraObjectId":7}
        ]}"#;
        let canvas = parse_canvas(synced_from_an_older_copy).expect("parse");
        assert_eq!(canvas.nodes[0].plec_object_id.as_deref(), Some("new"));
        assert_eq!(canvas.nodes[1].plec_stage.as_deref(), Some("collect"));
        assert_eq!(canvas.nodes[2].plec_object_id, None);
        assert!(canvas.nodes.iter().all(|node| node.extra.is_empty()));
        assert!(!render_canvas(&canvas).expect("render").contains("plura"));
    }

    #[test]
    fn empty_file_is_an_empty_canvas() {
        assert_eq!(parse_canvas("  \n").expect("parse"), Canvas::default());
        assert_eq!(parse_canvas("{}").expect("parse"), Canvas::default());
    }

    #[test]
    fn sample_passes_validation_and_broken_canvas_does_not() {
        let canvas = parse_canvas(OBSIDIAN_SAMPLE).expect("parse");
        assert_eq!(validate_canvas(&canvas), Vec::<String>::new());
        let broken = parse_canvas(
            r#"{"nodes":[{"id":"n","type":"file","x":0,"y":0,"width":1,"height":1,"color":"9"}],
               "edges":[{"id":"e","fromNode":"n","toNode":"ghost","toSide":"middle"}]}"#,
        )
        .expect("parse");
        assert_eq!(validate_canvas(&broken).len(), 4);
    }

    fn board_with_section() -> (Canvas, String) {
        let mut canvas = Canvas::default();
        let section = canvas.append_section("Diagnosis");
        (canvas, section)
    }

    #[test]
    fn cards_fill_a_section_without_overlap() {
        let (mut canvas, section) = board_with_section();
        let mut placed = Vec::new();
        for index in 0..7 {
            let card = CanvasNode::file_card(&format!("Papers/{index}.md"), "id", 0, 0);
            placed.push(
                canvas
                    .place_in_section(card, &section)
                    .expect("section exists"),
            );
        }
        let rects: Vec<Rect> = placed
            .iter()
            .map(|id| canvas.node(id).expect("node").rect())
            .collect();
        for (index, first) in rects.iter().enumerate() {
            for second in &rects[index + 1..] {
                assert!(!first.intersects(second));
            }
        }
        let section_rect = canvas.node(&section).expect("section").rect();
        for rect in &rects {
            assert!(rect.x >= section_rect.x && rect.right() <= section_rect.right());
            assert!(rect.y >= section_rect.y && rect.bottom() <= section_rect.bottom());
        }
        assert!(section_rect.height > SECTION_HEIGHT);
        assert_eq!(canvas.members_of(&section).len(), 7);
    }

    #[test]
    fn section_is_found_by_label_id_or_stage_alias() {
        let (mut canvas, section) = board_with_section();
        canvas.node_mut(&section).expect("section").plec_stage = Some("diagnose".to_owned());
        assert_eq!(
            canvas.find_section("diagnosis").map(|s| &s.id),
            Some(&section)
        );
        assert_eq!(canvas.find_section(&section).map(|s| &s.id), Some(&section));
        assert_eq!(
            canvas.find_section("Диагностика").map(|s| &s.id),
            Some(&section)
        );
        assert!(canvas.find_section("Training").is_none());
    }

    #[test]
    fn moving_a_section_carries_its_members() {
        let (mut canvas, section) = board_with_section();
        let inside = canvas
            .place_in_section(CanvasNode::text_card("in", 0, 0), &section)
            .expect("placed");
        let outside = canvas.place_outside_sections(CanvasNode::text_card("out", 0, 0));
        let inside_before = canvas.node(&inside).expect("inside").rect();
        let outside_before = canvas.node(&outside).expect("outside").rect();
        let change = NodeMove {
            x: Some(1000),
            y: Some(500),
            ..NodeMove::default()
        };
        canvas.move_node(&section, change, true).expect("move");
        let inside_after = canvas.node(&inside).expect("inside").rect();
        assert_eq!(inside_after.x - inside_before.x, 1000);
        assert_eq!(inside_after.y - inside_before.y, 500);
        assert_eq!(
            canvas.node(&outside).expect("outside").rect(),
            outside_before
        );
    }

    #[test]
    fn cards_outside_sections_avoid_everything() {
        let (mut canvas, section) = board_with_section();
        let first = canvas.place_outside_sections(CanvasNode::text_card("a", 0, 0));
        let second = canvas.place_outside_sections(CanvasNode::text_card("b", 0, 0));
        let section_rect = canvas.node(&section).expect("section").rect();
        let first_rect = canvas.node(&first).expect("first").rect();
        let second_rect = canvas.node(&second).expect("second").rect();
        assert!(!first_rect.intersects(&section_rect));
        assert!(!second_rect.intersects(&section_rect));
        assert!(!first_rect.intersects(&second_rect));
    }

    #[test]
    fn connect_requires_existing_distinct_items() {
        let (mut canvas, section) = board_with_section();
        let other = canvas.append_section("Training");
        let edge = canvas
            .connect(&section, &other, Some(" next "))
            .expect("connect");
        assert_eq!(edge.label.as_deref(), Some("next"));
        assert_eq!(edge.from_side.as_deref(), Some("right"));
        assert_eq!(edge.to_side.as_deref(), Some("left"));
        assert!(matches!(
            canvas.connect(&section, "ghost", None),
            Err(PlecError::NotFound(_))
        ));
        assert!(matches!(
            canvas.connect(&section, &section, None),
            Err(PlecError::InvalidArgument(_))
        ));
        assert_eq!(validate_canvas(&canvas), Vec::<String>::new());
    }

    #[test]
    fn removing_a_node_removes_its_edges() {
        let (mut canvas, section) = board_with_section();
        let other = canvas.append_section("Training");
        canvas.connect(&section, &other, None).expect("connect");
        assert_eq!(canvas.remove_items(std::slice::from_ref(&other)), 1);
        assert!(canvas.edges.is_empty());
        assert_eq!(canvas.nodes.len(), 1);
        assert_eq!(canvas.remove_items(&["ghost".to_owned()]), 0);
    }

    #[test]
    fn an_edge_can_be_removed_by_its_own_id() {
        let (mut canvas, section) = board_with_section();
        let other = canvas.append_section("Training");
        let edge = canvas.connect(&section, &other, None).expect("connect");
        assert_eq!(canvas.remove_items(&[edge.id]), 1);
        assert!(canvas.edges.is_empty());
        assert_eq!(canvas.nodes.len(), 2);
    }
}
