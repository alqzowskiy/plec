use std::fs;
use std::io;

use crate::board::{
    Canvas, CanvasNode, NODE_FILE, NODE_LINK, NODE_TEXT, NodeMove, parse_canvas, render_canvas,
};
use crate::error::{PluraError, PluraResult};
use crate::links::{normalize_key, truncate_characters};
use crate::model::ObjectRef;
use crate::vault::{
    BOARD_EXTENSION, BOARDS_FOLDER, VaultFileKind, classify, file_stem_for_title, revision_of,
    stamp_of, stem_of, write_atomic,
};

use super::objects::clean_title;
use super::sync::Inner;
use super::views::{
    BoardItemDraft, BoardMove, BoardView, EdgeView, ItemView, SectionView, VaultChange,
};

const ITEM_TEXT_CHARACTERS: usize = 400;

fn same_path(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

fn shows_object(node: &CanvasNode, object_id: &str, object_path: &str) -> bool {
    node.node_type == NODE_FILE
        && (node.plura_object_id.as_deref() == Some(object_id)
            || node
                .file
                .as_deref()
                .is_some_and(|file| same_path(file, object_path)))
}

fn resolve_item(canvas: &Canvas, reference: &str) -> PluraResult<String> {
    let reference = reference.trim();
    canvas
        .node(reference)
        .or_else(|| {
            canvas
                .nodes
                .iter()
                .find(|node| node.plura_object_id.as_deref() == Some(reference))
        })
        .or_else(|| canvas.find_section(reference))
        .map(|node| node.id.clone())
        .ok_or_else(|| PluraError::not_found(format!("board item '{reference}'")))
}

fn section_labels(canvas: &Canvas) -> String {
    let labels: Vec<&str> = canvas
        .sections()
        .filter_map(|section| section.label.as_deref())
        .collect();
    if labels.is_empty() {
        "this board has no sections".to_owned()
    } else {
        format!("available sections: {}", labels.join(", "))
    }
}

impl Inner {
    pub fn resolve_board(&self, reference: &str) -> PluraResult<String> {
        let wanted = reference.trim();
        let boards = self.index.boards()?;
        let name_key = normalize_key(
            wanted
                .strip_suffix(&format!(".{BOARD_EXTENSION}"))
                .unwrap_or(wanted),
        );
        boards
            .iter()
            .find(|board| same_path(&board.path, wanted))
            .or_else(|| {
                boards
                    .iter()
                    .find(|board| normalize_key(&board.name) == name_key)
            })
            .map(|board| board.path.clone())
            .ok_or_else(|| {
                let names: Vec<&str> = boards.iter().map(|board| board.name.as_str()).collect();
                PluraError::not_found(format!(
                    "board '{wanted}', available boards: {}",
                    names.join(", ")
                ))
            })
    }

    pub fn load_board(&self, path: &str) -> PluraResult<(Canvas, String)> {
        let bytes = fs::read(self.paths.absolute(path)).map_err(|error| match error.kind() {
            io::ErrorKind::NotFound => PluraError::not_found(format!("board '{path}'")),
            _ => PluraError::from(error),
        })?;
        let text = std::str::from_utf8(&bytes)
            .map_err(|_| PluraError::Parse(format!("'{path}' is not UTF-8 text")))?;
        Ok((parse_canvas(text)?, revision_of(&bytes)))
    }

    pub fn store_board(
        &mut self,
        path: &str,
        canvas: &Canvas,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let text = render_canvas(canvas)?;
        let absolute = self.paths.absolute(path);
        self.note(&absolute);
        write_atomic(&absolute, text.as_bytes())?;
        let revision = revision_of(text.as_bytes());
        let stamp = stamp_of(&absolute).unwrap_or_default();
        self.index_board(path, text.as_bytes(), revision.clone(), stamp, changes)?;
        Ok(revision)
    }

    pub fn save_board(
        &mut self,
        path: &str,
        canvas: &Canvas,
        expected_revision: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let (_, current_revision) = self.load_board(path)?;
        if current_revision != expected_revision.trim() {
            return Err(PluraError::RevisionConflict { current_revision });
        }
        self.store_board(path, canvas, changes)
    }

    fn object_shown_by(&self, node: &CanvasNode) -> PluraResult<Option<ObjectRef>> {
        if let Some(id) = &node.plura_object_id
            && let Some(found) = self.index.object_ref(id)?
        {
            return Ok(Some(found));
        }
        let Some(file) = &node.file else {
            return Ok(None);
        };
        Ok(self.index.locate_at(file)?.map(|located| ObjectRef {
            id: located.id,
            object_type: located.object_type,
            title: located.title,
        }))
    }

    fn item_view(&self, canvas: &Canvas, node: &CanvasNode) -> PluraResult<ItemView> {
        let mut view = ItemView {
            id: node.id.clone(),
            kind: node.node_type.clone(),
            x: node.x,
            y: node.y,
            width: node.width,
            height: node.height,
            section: canvas
                .section_containing(node)
                .map(|section| section.id.clone()),
            object: None,
            missing: false,
            text: None,
            url: None,
            file: None,
        };
        match node.node_type.as_str() {
            NODE_FILE => {
                let object = self.object_shown_by(node)?;
                let points_to_object_file = node
                    .file
                    .as_deref()
                    .and_then(classify)
                    .is_some_and(|kind| matches!(kind, VaultFileKind::Object(_)));
                if object.is_some() || points_to_object_file {
                    view.kind = "object".to_owned();
                    view.missing = object.is_none();
                }
                if object.is_none() {
                    view.file = node.file.clone();
                }
                view.object = object;
            }
            NODE_TEXT => {
                view.text = node
                    .text
                    .as_deref()
                    .map(|text| truncate_characters(text, ITEM_TEXT_CHARACTERS));
            }
            NODE_LINK => view.url = node.url.clone(),
            _ => {}
        }
        Ok(view)
    }

    pub fn board_view(&self, path: &str) -> PluraResult<BoardView> {
        let (canvas, revision) = self.load_board(path)?;
        let sections = canvas
            .sections()
            .map(|section| SectionView {
                id: section.id.clone(),
                label: section.label.clone(),
                stage: section.plura_stage.clone(),
                x: section.x,
                y: section.y,
                width: section.width,
                height: section.height,
            })
            .collect();
        let items = canvas
            .nodes
            .iter()
            .filter(|node| !node.is_group())
            .map(|node| self.item_view(&canvas, node))
            .collect::<PluraResult<Vec<_>>>()?;
        let edges = canvas
            .edges
            .iter()
            .map(|edge| EdgeView {
                id: edge.id.clone(),
                from: edge.from_node.clone(),
                to: edge.to_node.clone(),
                label: edge.label.clone(),
            })
            .collect();
        Ok(BoardView {
            name: stem_of(path).to_owned(),
            path: path.to_owned(),
            revision,
            sections,
            items,
            edges,
        })
    }

    pub fn create_board(
        &mut self,
        name: &str,
        sections: &[String],
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let name = clean_title(name)?;
        let path = format!(
            "{BOARDS_FOLDER}/{}.{BOARD_EXTENSION}",
            file_stem_for_title(&name)
        );
        if self.is_taken(&path) {
            return Err(PluraError::invalid(format!(
                "a board named '{name}' already exists"
            )));
        }
        let mut canvas = Canvas::default();
        for label in sections
            .iter()
            .map(|label| label.trim())
            .filter(|label| !label.is_empty())
        {
            canvas.append_section(label);
        }
        self.store_board(&path, &canvas, changes)?;
        Ok(path)
    }

    pub fn add_to_board(
        &mut self,
        board: &str,
        draft: &BoardItemDraft,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<(String, String)> {
        let path = self.resolve_board(board)?;
        let (mut canvas, _) = self.load_board(&path)?;
        let text = draft
            .text
            .as_deref()
            .map(str::trim)
            .filter(|text| !text.is_empty());
        let mut node = match (draft.object_id.as_deref(), text) {
            (Some(object_id), None) => {
                let located = self
                    .index
                    .locate(object_id.trim())?
                    .ok_or_else(|| PluraError::not_found(format!("object '{object_id}'")))?;
                self.ensure_persisted(&located.id, changes)?;
                let already_shown = canvas
                    .nodes
                    .iter()
                    .position(|node| shows_object(node, &located.id, &located.path));
                match already_shown {
                    Some(position) if !requests_placement(draft) => {
                        return Ok((path, canvas.nodes[position].id.clone()));
                    }
                    Some(position) => canvas.nodes.remove(position),
                    None => CanvasNode::file_card(&located.path, &located.id, 0, 0),
                }
            }
            (None, Some(text)) => CanvasNode::text_card(text, 0, 0),
            _ => {
                return Err(PluraError::invalid("pass exactly one of object_id or text"));
            }
        };
        if draft.width.is_some_and(|width| width <= 0)
            || draft.height.is_some_and(|height| height <= 0)
        {
            return Err(PluraError::invalid("width and height must be positive"));
        }
        node.width = draft.width.unwrap_or(node.width);
        node.height = draft.height.unwrap_or(node.height);
        let item_id = place_node(&mut canvas, node, draft)?;
        self.store_board(&path, &canvas, changes)?;
        Ok((path, item_id))
    }

    pub fn connect_on_board(
        &mut self,
        board: &str,
        from: &str,
        to: &str,
        label: Option<&str>,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<(String, String)> {
        let path = self.resolve_board(board)?;
        let (mut canvas, _) = self.load_board(&path)?;
        let from = resolve_item(&canvas, from)?;
        let to = resolve_item(&canvas, to)?;
        let edge = canvas.connect(&from, &to, label)?;
        self.store_board(&path, &canvas, changes)?;
        Ok((path, edge.id))
    }

    pub fn move_board_items(
        &mut self,
        board: &str,
        moves: &[BoardMove],
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        if moves.is_empty() {
            return Err(PluraError::invalid("pass at least one move"));
        }
        let path = self.resolve_board(board)?;
        let (mut canvas, _) = self.load_board(&path)?;
        for item in moves {
            let id = resolve_item(&canvas, &item.id)?;
            let change = NodeMove {
                x: item.x,
                y: item.y,
                width: item.width,
                height: item.height,
            };
            canvas.move_node(&id, change, true)?;
        }
        self.store_board(&path, &canvas, changes)?;
        Ok(path)
    }

    pub fn remove_from_board(
        &mut self,
        board: &str,
        items: &[String],
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<(String, usize)> {
        let path = self.resolve_board(board)?;
        let (mut canvas, _) = self.load_board(&path)?;
        let ids: Vec<String> = items
            .iter()
            .map(|reference| {
                let is_edge = canvas.edges.iter().any(|edge| edge.id == reference.trim());
                if is_edge {
                    Ok(reference.trim().to_owned())
                } else {
                    resolve_item(&canvas, reference)
                }
            })
            .collect::<PluraResult<_>>()?;
        let removed = canvas.remove_items(&ids);
        if removed == 0 {
            return Err(PluraError::not_found("board items to remove"));
        }
        self.store_board(&path, &canvas, changes)?;
        Ok((path, removed))
    }

    pub fn rename_board(
        &mut self,
        board: &str,
        name: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let path = self.resolve_board(board)?;
        let name = clean_title(name)?;
        let renamed = format!(
            "{BOARDS_FOLDER}/{}.{BOARD_EXTENSION}",
            file_stem_for_title(&name)
        );
        if renamed == path {
            return Ok(path);
        }
        if !same_path(&renamed, &path) && self.is_taken(&renamed) {
            return Err(PluraError::invalid(format!(
                "a board named '{name}' already exists"
            )));
        }
        let source = self.paths.absolute(&path);
        let target = self.paths.absolute(&renamed);
        self.note(&source);
        self.note(&target);
        fs::rename(source, target)?;
        self.forget_file(&path, changes)?;
        self.refresh_file(&renamed, changes)?;
        Ok(renamed)
    }

    pub fn repoint_boards(
        &mut self,
        object_id: &str,
        previous_path: &str,
        path: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<()> {
        if previous_path == path {
            return Ok(());
        }
        for board in self.index.boards_containing(object_id, previous_path)? {
            let Ok((mut canvas, _)) = self.load_board(&board.path) else {
                continue;
            };
            let mut touched = false;
            for node in canvas
                .nodes
                .iter_mut()
                .filter(|node| shows_object(node, object_id, previous_path))
            {
                node.file = Some(path.to_owned());
                touched = true;
            }
            if touched {
                self.store_board(&board.path, &canvas, changes)?;
            }
        }
        Ok(())
    }
}

fn requests_placement(draft: &BoardItemDraft) -> bool {
    draft.section.is_some() || (draft.x.is_some() && draft.y.is_some())
}

fn place_node(
    canvas: &mut Canvas,
    mut node: CanvasNode,
    draft: &BoardItemDraft,
) -> PluraResult<String> {
    if let (Some(x), Some(y)) = (draft.x, draft.y) {
        node.x = x;
        node.y = y;
        let id = node.id.clone();
        canvas.nodes.push(node);
        return Ok(id);
    }
    match draft.section.as_deref() {
        Some(section) => {
            let section_id = canvas
                .find_section(section)
                .map(|found| found.id.clone())
                .ok_or_else(|| {
                    PluraError::not_found(format!(
                        "section '{section}', {}",
                        section_labels(canvas)
                    ))
                })?;
            canvas
                .place_in_section(node, &section_id)
                .ok_or_else(|| PluraError::not_found(format!("section '{section}'")))
        }
        None => Ok(canvas.place_outside_sections(node)),
    }
}
