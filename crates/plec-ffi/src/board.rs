use plec_core as core;
use plec_core::board::{
    Canvas, CanvasEdge, CanvasNode, NODE_FILE, NODE_GROUP, NODE_LINK, NODE_TEXT,
};
use plec_core::vault::VaultFileKind;

use crate::types::ObjectType;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum BoardNodeKind {
    Object,
    Text,
    Link,
    Section,
    File,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct BoardCard {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub preview: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct BoardNode {
    pub id: String,
    pub kind: BoardNodeKind,
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
    pub color: Option<String>,
    pub text: Option<String>,
    pub file: Option<String>,
    pub url: Option<String>,
    pub label: Option<String>,
    pub object_id: Option<String>,
    pub stage: Option<String>,
    pub card: Option<BoardCard>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct BoardEdge {
    pub id: String,
    pub from_node: String,
    pub to_node: String,
    pub from_side: Option<String>,
    pub to_side: Option<String>,
    pub label: Option<String>,
    pub color: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BoardDocument {
    pub path: String,
    pub name: String,
    pub revision: String,
    pub nodes: Vec<BoardNode>,
    pub edges: Vec<BoardEdge>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct BoardMetrics {
    pub object_card_width: i64,
    pub object_card_height: i64,
    pub text_card_width: i64,
    pub text_card_height: i64,
    pub section_width: i64,
    pub section_height: i64,
    pub section_gap: i64,
    pub section_padding: i64,
    pub card_gap: i64,
}

fn kind_of(workspace: &core::Workspace, node: &CanvasNode) -> BoardNodeKind {
    match node.node_type.as_str() {
        NODE_GROUP => BoardNodeKind::Section,
        NODE_TEXT => BoardNodeKind::Text,
        NODE_LINK => BoardNodeKind::Link,
        NODE_FILE => {
            let points_to_object = node
                .file
                .as_deref()
                .and_then(|file| workspace.classify_path(file))
                .is_some_and(|kind| matches!(kind, VaultFileKind::Object(_)));
            if node.plec_object_id.is_some() || points_to_object {
                BoardNodeKind::Object
            } else {
                BoardNodeKind::File
            }
        }
        _ => BoardNodeKind::File,
    }
}

fn node_type_for(kind: BoardNodeKind) -> &'static str {
    match kind {
        BoardNodeKind::Object | BoardNodeKind::File => NODE_FILE,
        BoardNodeKind::Text => NODE_TEXT,
        BoardNodeKind::Link => NODE_LINK,
        BoardNodeKind::Section => NODE_GROUP,
    }
}

fn card_for(workspace: &core::Workspace, node: &CanvasNode) -> Option<BoardCard> {
    let by_id = node
        .plec_object_id
        .as_deref()
        .and_then(|id| workspace.object_summary(id).ok().flatten());
    let summary = by_id.or_else(|| {
        node.file
            .as_deref()
            .and_then(|file| workspace.object_summary_at(file).ok().flatten())
    })?;
    Some(BoardCard {
        id: summary.id,
        object_type: summary.object_type.into(),
        title: summary.title,
        preview: summary.preview,
    })
}

pub fn document_from(
    workspace: &core::Workspace,
    path: String,
    canvas: &Canvas,
    revision: String,
) -> BoardDocument {
    let nodes = canvas
        .nodes
        .iter()
        .map(|node| {
            let kind = kind_of(workspace, node);
            let card = (kind == BoardNodeKind::Object)
                .then(|| card_for(workspace, node))
                .flatten();
            BoardNode {
                id: node.id.clone(),
                kind,
                x: node.x,
                y: node.y,
                width: node.width,
                height: node.height,
                color: node.color.clone(),
                text: node.text.clone(),
                file: node.file.clone(),
                url: node.url.clone(),
                label: node.label.clone(),
                object_id: card
                    .as_ref()
                    .map(|card| card.id.clone())
                    .or_else(|| node.plec_object_id.clone()),
                stage: node.plec_stage.clone(),
                card,
            }
        })
        .collect();
    let edges = canvas
        .edges
        .iter()
        .map(|edge| BoardEdge {
            id: edge.id.clone(),
            from_node: edge.from_node.clone(),
            to_node: edge.to_node.clone(),
            from_side: edge.from_side.clone(),
            to_side: edge.to_side.clone(),
            label: edge.label.clone(),
            color: edge.color.clone(),
        })
        .collect();
    BoardDocument {
        name: core::vault::stem_of(&path).to_owned(),
        path,
        revision,
        nodes,
        edges,
    }
}

pub fn merged_canvas(current: &Canvas, nodes: Vec<BoardNode>, edges: Vec<BoardEdge>) -> Canvas {
    let merged_nodes = nodes
        .into_iter()
        .map(|node| {
            let existing = current.node(&node.id).cloned();
            let node_type = existing.as_ref().map_or_else(
                || node_type_for(node.kind).to_owned(),
                |found| found.node_type.clone(),
            );
            CanvasNode {
                id: node.id,
                node_type,
                x: node.x,
                y: node.y,
                width: node.width,
                height: node.height,
                color: node.color,
                text: node.text,
                file: node.file,
                url: node.url,
                label: node.label,
                plec_object_id: node.object_id,
                plec_stage: node.stage,
                ..existing.unwrap_or_default()
            }
        })
        .collect();
    let merged_edges = edges
        .into_iter()
        .map(|edge| {
            let existing = current
                .edges
                .iter()
                .find(|found| found.id == edge.id)
                .cloned();
            CanvasEdge {
                id: edge.id,
                from_node: edge.from_node,
                to_node: edge.to_node,
                from_side: edge.from_side,
                to_side: edge.to_side,
                label: edge.label,
                color: edge.color,
                ..existing.unwrap_or_default()
            }
        })
        .collect();
    Canvas {
        nodes: merged_nodes,
        edges: merged_edges,
        extra: current.extra.clone(),
    }
}

#[uniffi::export]
pub fn board_metrics() -> BoardMetrics {
    BoardMetrics {
        object_card_width: core::board::OBJECT_CARD_WIDTH,
        object_card_height: core::board::OBJECT_CARD_HEIGHT,
        text_card_width: core::board::TEXT_CARD_WIDTH,
        text_card_height: core::board::TEXT_CARD_HEIGHT,
        section_width: core::board::SECTION_WIDTH,
        section_height: core::board::SECTION_HEIGHT,
        section_gap: core::board::SECTION_GAP,
        section_padding: core::board::SECTION_PADDING,
        card_gap: core::board::CARD_GAP,
    }
}

#[uniffi::export]
pub fn new_board_element_id() -> String {
    core::board::new_element_id()
}
