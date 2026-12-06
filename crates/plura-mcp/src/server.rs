use std::sync::{Arc, OnceLock};

use plura_core::arxiv::HttpArxivSource;
use plura_core::{
    BoardItemDraft, BoardMove, ListQuery, ObjectDraft, ObjectPatch, ObjectType, PluraError,
    PluraResult, Workspace,
};
use rmcp::handler::server::router::tool::ToolRouter;
use rmcp::handler::server::wrapper::Parameters;
use rmcp::model::{CallToolResult, ContentBlock, Implementation, ServerCapabilities, ServerConfig};
use rmcp::{ErrorData, ServerHandler, tool, tool_handler, tool_router};
use serde_json::{Value, json};

use crate::instructions::{SERVER_INSTRUCTIONS, SERVER_NAME};
use crate::params::{
    AddToBoardParameters, ConnectOnBoardParameters, CreateBoardParameters, CreateObjectParameters,
    GetBoardParameters, ImportArxivParameters, LinkObjectsParameters, ListObjectsParameters,
    MoveBoardItemsParameters, ObjectIdParameters, PageParameters, RemoveFromBoardParameters,
    SearchParameters, UnlinkObjectsParameters, UpdateObjectParameters,
};
use crate::render::{
    LARGEST_PAGE, board_item_json, board_json, brief_json, error_json, field_map, field_patch,
    page_limit, relations_json, saved_json, summary_json,
};

const LARGEST_CREATE_BATCH: usize = 20;
const DEFAULT_SEARCH_LIMIT: u32 = 20;
const DEFAULT_LIST_LIMIT: u32 = 50;

#[derive(Default)]
struct ArxivClient {
    source: OnceLock<HttpArxivSource>,
}

impl ArxivClient {
    fn source(&self) -> PluraResult<&HttpArxivSource> {
        if let Some(source) = self.source.get() {
            return Ok(source);
        }
        let created = HttpArxivSource::new()?;
        Ok(self.source.get_or_init(|| created))
    }
}

pub struct PluraServer {
    workspace: Arc<Workspace>,
    arxiv: Arc<ArxivClient>,
    tool_router: ToolRouter<Self>,
}

impl PluraServer {
    pub fn new(workspace: Arc<Workspace>) -> Self {
        Self {
            workspace,
            arxiv: Arc::new(ArxivClient::default()),
            tool_router: Self::tool_router(),
        }
    }

    async fn answer(
        &self,
        work: impl FnOnce(&Workspace, &ArxivClient) -> PluraResult<Value> + Send + 'static,
    ) -> Result<CallToolResult, ErrorData> {
        let workspace = Arc::clone(&self.workspace);
        let arxiv = Arc::clone(&self.arxiv);
        let outcome = tokio::task::spawn_blocking(move || work(&workspace, &arxiv))
            .await
            .map_err(|failure| {
                ErrorData::internal_error(format!("storage task failed: {failure}"), None)
            })?;
        match outcome {
            Ok(value) => Ok(CallToolResult::success(vec![ContentBlock::json(&value)?])),
            Err(error) => Ok(CallToolResult::error(vec![ContentBlock::json(
                error_json(&error),
            )?])),
        }
    }
}

fn create_one(workspace: &Workspace, object: crate::params::NewObject) -> PluraResult<Value> {
    let draft = ObjectDraft {
        object_type: object.object_type.into(),
        title: object.title,
        fields: field_map(object.fields)?,
        tags: object.tags,
        body: object.body.unwrap_or_default(),
        relations: Vec::new(),
    };
    workspace
        .create_object(draft)
        .map(|detail| brief_json(&detail))
}

#[tool_router]
impl PluraServer {
    #[tool(
        description = "Full-text search across titles, bodies, fields and tags. Returns id, type, title and a snippet for each hit."
    )]
    async fn search(
        &self,
        Parameters(parameters): Parameters<SearchParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let object_types: Vec<ObjectType> =
                parameters.types.into_iter().map(Into::into).collect();
            let limit = page_limit(parameters.limit, DEFAULT_SEARCH_LIMIT);
            let hits = workspace.search(&parameters.query, &object_types, limit)?;
            let results: Vec<Value> = hits
                .iter()
                .map(|hit| {
                    json!({
                        "id": hit.id,
                        "type": hit.object_type,
                        "title": hit.title,
                        "snippet": hit.snippet,
                    })
                })
                .collect();
            Ok(json!({ "count": results.len(), "results": results }))
        })
        .await
    }

    #[tool(
        description = "List objects with optional filters by type, direction, tag, status and stance. Sorted and paged, at most 100 per call."
    )]
    async fn list_objects(
        &self,
        Parameters(parameters): Parameters<ListObjectsParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let limit = page_limit(parameters.limit, DEFAULT_LIST_LIMIT);
            let offset = parameters.offset.unwrap_or(0);
            let page = workspace.list_objects(&ListQuery {
                object_type: parameters.object_type.map(Into::into),
                direction: parameters.direction,
                tag: parameters.tag,
                status: parameters.status,
                stance: parameters.stance,
                sort: parameters.sort.map(Into::into).unwrap_or_default(),
                descending: parameters.descending,
                limit,
                offset,
            })?;
            let items: Vec<Value> = page.items.iter().map(summary_json).collect();
            let shown = u64::from(offset) + items.len() as u64;
            Ok(json!({
                "total": page.total,
                "offset": offset,
                "has_more": shown < page.total,
                "items": items,
            }))
        })
        .await
    }

    #[tool(
        description = "Read one object in full: fields, tags, body, typed relations, outgoing links, backlinks, the boards it is on and its revision."
    )]
    async fn get_object(
        &self,
        Parameters(parameters): Parameters<ObjectIdParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| Ok(json!(workspace.get_object(&parameters.id)?)))
            .await
    }

    #[tool(
        description = "Create one to twenty objects of any type. Returns id, path and revision of each created object."
    )]
    async fn create_object(
        &self,
        Parameters(parameters): Parameters<CreateObjectParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let count = parameters.objects.len();
            if count == 0 || count > LARGEST_CREATE_BATCH {
                return Err(PluraError::invalid(format!(
                    "pass between 1 and {LARGEST_CREATE_BATCH} objects, got {count}"
                )));
            }
            let mut created: Vec<Value> = Vec::with_capacity(count);
            for (position, object) in parameters.objects.into_iter().enumerate() {
                match create_one(workspace, object) {
                    Ok(brief) => created.push(brief),
                    Err(error) => {
                        return Ok(json!({
                            "created": created,
                            "failed_index": position,
                            "error": error_json(&error)["error"],
                        }));
                    }
                }
            }
            Ok(json!({ "created": created }))
        })
        .await
    }

    #[tool(
        description = "Import a paper from arXiv by link or identifier. Fills title, authors, year, abstract and url. Returns the existing paper instead of creating a duplicate."
    )]
    async fn import_arxiv(
        &self,
        Parameters(parameters): Parameters<ImportArxivParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, arxiv| {
            let outcome = workspace.import_arxiv(arxiv.source()?, &parameters.reference)?;
            Ok(json!({
                "created": outcome.created,
                "object": saved_json(&outcome.object),
            }))
        })
        .await
    }

    #[tool(
        description = "Change the title, fields, tags or body of an object. Requires expected_revision and fails with revision_conflict when the file changed in the meantime."
    )]
    async fn update_object(
        &self,
        Parameters(parameters): Parameters<UpdateObjectParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let patch = ObjectPatch {
                title: parameters.title,
                fields: field_patch(parameters.fields)?,
                tags: parameters.tags,
                body: parameters.body,
            };
            if patch.is_empty() {
                return Err(PluraError::invalid(
                    "nothing to change, pass title, fields, tags or body",
                ));
            }
            let detail =
                workspace.update_object(&parameters.id, patch, &parameters.expected_revision)?;
            Ok(saved_json(&detail))
        })
        .await
    }

    #[tool(
        description = "Move an object to the trash. It can be brought back with restore_object. Nothing is deleted permanently."
    )]
    async fn trash_object(
        &self,
        Parameters(parameters): Parameters<ObjectIdParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let entry = workspace.trash_object(&parameters.id)?;
            Ok(json!({ "trashed": entry }))
        })
        .await
    }

    #[tool(description = "Bring a trashed object back by its id.")]
    async fn restore_object(
        &self,
        Parameters(parameters): Parameters<ObjectIdParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let detail = workspace.restore_object(&parameters.id)?;
            Ok(json!({ "restored": brief_json(&detail) }))
        })
        .await
    }

    #[tool(
        description = "Add a typed relation from one object to another: relates_to, supports, contradicts, builds_on or part_of."
    )]
    async fn link_objects(
        &self,
        Parameters(parameters): Parameters<LinkObjectsParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let detail = workspace.link_objects(
                &parameters.source_id,
                &parameters.target_id,
                parameters.relation.into(),
            )?;
            Ok(relations_json(&detail))
        })
        .await
    }

    #[tool(description = "Remove typed relations from one object to another.")]
    async fn unlink_objects(
        &self,
        Parameters(parameters): Parameters<UnlinkObjectsParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let detail = workspace.unlink_objects(
                &parameters.source_id,
                &parameters.target_id,
                parameters.relation.map(Into::into),
            )?;
            Ok(relations_json(&detail))
        })
        .await
    }

    #[tool(description = "List every tag with the number of objects that carry it.")]
    async fn list_tags(
        &self,
        Parameters(parameters): Parameters<PageParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let limit = page_limit(parameters.limit, LARGEST_PAGE) as usize;
            let offset = parameters.offset.unwrap_or(0) as usize;
            let tags = workspace.list_tags()?;
            let page: Vec<_> = tags.iter().skip(offset).take(limit).collect();
            Ok(json!({
                "total": tags.len(),
                "offset": offset,
                "has_more": offset + page.len() < tags.len(),
                "tags": page,
            }))
        })
        .await
    }

    #[tool(description = "List boards with their names, paths and number of object cards.")]
    async fn list_boards(
        &self,
        Parameters(parameters): Parameters<PageParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let limit = page_limit(parameters.limit, LARGEST_PAGE) as usize;
            let offset = parameters.offset.unwrap_or(0) as usize;
            let boards = workspace.list_boards()?;
            let page: Vec<Value> = boards
                .iter()
                .skip(offset)
                .take(limit)
                .map(|board| {
                    json!({
                        "name": board.name,
                        "path": board.path,
                        "object_cards": board.item_count,
                    })
                })
                .collect();
            Ok(json!({
                "total": boards.len(),
                "offset": offset,
                "has_more": offset + page.len() < boards.len(),
                "boards": page,
            }))
        })
        .await
    }

    #[tool(
        description = "Read a board in compact form: sections, items with coordinates and the section each one sits in, and arrows."
    )]
    async fn get_board(
        &self,
        Parameters(parameters): Parameters<GetBoardParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let view = workspace.get_board(&parameters.board)?;
            Ok(board_json(
                &view,
                parameters.offset.unwrap_or(0),
                page_limit(parameters.limit, LARGEST_PAGE),
            ))
        })
        .await
    }

    #[tool(
        description = "Create an empty board, optionally with named sections laid out left to right."
    )]
    async fn create_board(
        &self,
        Parameters(parameters): Parameters<CreateBoardParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let view = workspace.create_board(&parameters.name, &parameters.sections)?;
            Ok(board_json(&view, 0, LARGEST_PAGE))
        })
        .await
    }

    #[tool(
        description = "Put an object card or a text note on a board. Give a section and the server finds a free spot inside it, or give exact x and y."
    )]
    async fn add_to_board(
        &self,
        Parameters(parameters): Parameters<AddToBoardParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let draft = BoardItemDraft {
                object_id: parameters.object_id,
                text: parameters.text,
                section: parameters.section,
                x: parameters.x,
                y: parameters.y,
                width: parameters.width,
                height: parameters.height,
            };
            let (view, item_id) = workspace.add_to_board(&parameters.board, &draft)?;
            Ok(json!({
                "board": view.path,
                "revision": view.revision,
                "item": board_item_json(&view, &item_id),
            }))
        })
        .await
    }

    #[tool(description = "Draw an arrow between two items on a board, with an optional label.")]
    async fn connect_on_board(
        &self,
        Parameters(parameters): Parameters<ConnectOnBoardParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let (view, edge_id) = workspace.connect_on_board(
                &parameters.board,
                &parameters.from,
                &parameters.to,
                parameters.label.as_deref(),
            )?;
            let edge = view.edges.iter().find(|edge| edge.id == edge_id);
            Ok(json!({
                "board": view.path,
                "revision": view.revision,
                "edge": edge,
            }))
        })
        .await
    }

    #[tool(description = "Move or resize several board items in one call.")]
    async fn move_board_items(
        &self,
        Parameters(parameters): Parameters<MoveBoardItemsParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let count = parameters.moves.len();
            if count == 0 || count > LARGEST_PAGE as usize {
                return Err(PluraError::invalid(format!(
                    "pass between 1 and {LARGEST_PAGE} moves, got {count}"
                )));
            }
            let moves: Vec<BoardMove> = parameters
                .moves
                .into_iter()
                .map(|item| BoardMove {
                    id: item.id,
                    x: item.x,
                    y: item.y,
                    width: item.width,
                    height: item.height,
                })
                .collect();
            let view = workspace.move_board_items(&parameters.board, &moves)?;
            Ok(json!({
                "board": view.path,
                "revision": view.revision,
                "moved": count,
            }))
        })
        .await
    }

    #[tool(
        description = "Take items or arrows off a board. The objects themselves stay in the knowledge base."
    )]
    async fn remove_from_board(
        &self,
        Parameters(parameters): Parameters<RemoveFromBoardParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let (view, removed) =
                workspace.remove_from_board(&parameters.board, &parameters.items)?;
            Ok(json!({
                "board": view.path,
                "revision": view.revision,
                "removed": removed,
            }))
        })
        .await
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for PluraServer {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new(SERVER_NAME, env!("CARGO_PKG_VERSION")))
            .with_instructions(SERVER_INSTRUCTIONS)
    }
}
