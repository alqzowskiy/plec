use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock, PoisonError, RwLock};

use plec_core::arxiv::HttpArxivSource;
use plec_core::doi::HttpDoiSource;
use plec_core::settings::{Space, find_space, load_settings, name_of_space, same_folder};
use plec_core::{
    BoardItemDraft, BoardMove, FieldDefinition, FieldFilter, Language, ListQuery, ObjectDraft,
    ObjectPatch, ObjectType, PlecError, PlecResult, SpaceDescription, VaultChange, VaultObserver,
    Workspace,
};
use rmcp::handler::server::router::prompt::PromptRouter;
use rmcp::handler::server::router::tool::ToolRouter;
use rmcp::handler::server::wrapper::Parameters;
use rmcp::model::{
    CallToolResult, ContentBlock, Implementation, InitializeRequestParams, InitializeResult,
    ListToolsResult, PaginatedRequestParams, ProtocolVersion, ResultType, ServerCapabilities,
    ServerConfig, Tool,
};
use rmcp::service::{Peer, RequestContext};
use rmcp::{ErrorData, RoleServer, ServerHandler, prompt_handler, tool, tool_handler, tool_router};
use serde_json::{Map, Value, json};

use crate::import::import_arxiv_answer;
use crate::instructions::{SERVER_NAME, fields_description, instructions_for};
use crate::params::{
    AddToBoardParameters, ConnectOnBoardParameters, CreateBoardParameters, CreateObjectParameters,
    ExportBibtexParameters, FIELDS_MARKER, GetBoardParameters, ImportArxivParameters,
    ImportBibtexParameters, ImportDoiParameters, LinkObjectsParameters, ListObjectsParameters,
    MoveBoardItemsParameters, ObjectIdParameters, PageParameters, RemoveFromBoardParameters,
    SearchParameters, SwitchSpaceParameters, TYPE_ID_MARKER, UnlinkObjectsParameters,
    UpdateObjectParameters,
};
use crate::render::{
    LARGEST_PAGE, board_item_json, board_json, brief_json, describe_space_json, error_json,
    field_map, field_patch, filter_value, page_limit, relations_json, saved_json, summary_json,
};

const LARGEST_CREATE_BATCH: usize = 20;
const DEFAULT_SEARCH_LIMIT: u32 = 20;
const DEFAULT_LIST_LIMIT: u32 = 50;

#[derive(Default)]
pub(crate) struct ArxivClient {
    source: OnceLock<HttpArxivSource>,
    doi: OnceLock<HttpDoiSource>,
}

impl ArxivClient {
    fn source(&self) -> PlecResult<&HttpArxivSource> {
        if let Some(source) = self.source.get() {
            return Ok(source);
        }
        let created = HttpArxivSource::new()?;
        Ok(self.source.get_or_init(|| created))
    }

    fn doi_source(&self) -> PlecResult<&HttpDoiSource> {
        if let Some(source) = self.doi.get() {
            return Ok(source);
        }
        let created = HttpDoiSource::new()?;
        Ok(self.doi.get_or_init(|| created))
    }
}

#[derive(Clone)]
pub struct ActiveSpace {
    pub name: String,
    pub path: PathBuf,
    pub workspace: Arc<Workspace>,
}

impl ActiveSpace {
    pub fn open(path: PathBuf, seeds_starter_data: bool) -> PlecResult<Self> {
        let workspace =
            Workspace::open_with_starter_data(&path, Language::system(), seeds_starter_data)?;
        if let Err(error) = workspace.start_watching() {
            eprintln!("plec-mcp: file watching is off, {error}");
        }
        Ok(Self {
            name: name_of_space(&load_settings(), &path),
            path,
            workspace,
        })
    }

    fn notice_about_the_app(&self) -> Option<String> {
        let settings = load_settings();
        let shown = settings.vault_path.as_deref()?;
        if same_folder(shown, &self.path) {
            return None;
        }
        Some(format!(
            "The Plec app is showing the space '{}', but you are working in '{}'. Tell the user, \
             and call switch_space if they want you to work in the other one.",
            name_of_space(&settings, shown),
            self.name
        ))
    }

    fn label(&self, mut value: Value) -> Value {
        if let Value::Object(fields) = &mut value {
            fields.insert("space".to_owned(), Value::from(self.name.as_str()));
            if let Some(notice) = self.notice_about_the_app() {
                fields.insert("notice".to_owned(), Value::from(notice));
            }
            let problems = self.workspace.space().problems;
            if !problems.is_empty() {
                fields.insert("space_problems".to_owned(), json!(problems));
            }
        }
        value
    }
}

struct ToolListNotifier {
    peer: Mutex<Option<Peer<RoleServer>>>,
    runtime: Option<tokio::runtime::Handle>,
}

impl ToolListNotifier {
    fn notify(&self) {
        let peer = self
            .peer
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        if let (Some(peer), Some(runtime)) = (peer, &self.runtime) {
            runtime.spawn(async move {
                let _ = peer.notify_tool_list_changed().await;
            });
        }
    }
}

impl VaultObserver for ToolListNotifier {
    fn vault_changed(&self, changes: &[VaultChange]) {
        if changes.contains(&VaultChange::SpaceChanged) {
            self.notify();
        }
    }
}

fn patch_schema(object: &mut Map<String, Value>, ids: &[Value], fields: Option<&str>) {
    if object.remove(TYPE_ID_MARKER).is_some() {
        let nullable = matches!(
            object.get("type"),
            Some(Value::Array(kinds)) if kinds.iter().any(|kind| kind == "null")
        );
        let mut allowed = ids.to_vec();
        if nullable {
            allowed.push(Value::Null);
        }
        object.insert("enum".to_owned(), Value::Array(allowed));
    }
    if object.remove(FIELDS_MARKER).is_some()
        && let Some(text) = fields
    {
        object.insert("description".to_owned(), Value::from(text));
    }
    for value in object.values_mut() {
        match value {
            Value::Object(child) => patch_schema(child, ids, fields),
            Value::Array(items) => {
                for item in items {
                    if let Value::Object(child) = item {
                        patch_schema(child, ids, fields);
                    }
                }
            }
            _ => {}
        }
    }
}

pub fn described_tool(mut tool: Tool, space: &SpaceDescription) -> Tool {
    let ids: Vec<Value> = space
        .types
        .iter()
        .map(|definition| Value::from(definition.id.as_str()))
        .collect();
    let fields = fields_description(space);
    let mut schema = (*tool.input_schema).clone();
    patch_schema(&mut schema, &ids, fields.as_deref());
    tool.input_schema = Arc::new(schema);
    tool
}

#[derive(Clone)]
struct Agent {
    name: Arc<RwLock<Option<String>>>,
    session: String,
}

impl Agent {
    fn new() -> Self {
        Self {
            name: Arc::new(RwLock::new(None)),
            session: uuid::Uuid::new_v4().to_string(),
        }
    }

    fn introduce(&self, client: &Implementation) {
        let shown = client
            .title
            .as_deref()
            .map(str::trim)
            .filter(|title| !title.is_empty())
            .unwrap_or(match client.name.trim() {
                "claude-ai" => "Claude Desktop",
                "claude-code" => "Claude Code",
                "" => "Agent",
                other => other,
            })
            .to_owned();
        *self.name.write().unwrap_or_else(PoisonError::into_inner) = Some(shown);
    }

    fn sign(&self, workspace: &Workspace) {
        let name = self
            .name
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        workspace.set_actor(name.as_deref().unwrap_or("Agent"), &self.session);
    }
}

pub struct PlecServer {
    active: Arc<RwLock<ActiveSpace>>,
    arxiv: Arc<ArxivClient>,
    agent: Agent,
    notifier: Arc<ToolListNotifier>,
    tool_router: ToolRouter<Self>,
    prompt_router: PromptRouter<Self>,
}

fn current(active: &RwLock<ActiveSpace>) -> ActiveSpace {
    active
        .read()
        .unwrap_or_else(PoisonError::into_inner)
        .clone()
}

fn storage_task_failed(failure: tokio::task::JoinError) -> ErrorData {
    ErrorData::internal_error(format!("storage task failed: {failure}"), None)
}

fn tool_result(
    space: &ActiveSpace,
    outcome: PlecResult<Value>,
) -> Result<CallToolResult, ErrorData> {
    match outcome {
        Ok(value) => Ok(CallToolResult::success(vec![ContentBlock::json(
            space.label(value),
        )?])),
        Err(error) => Ok(CallToolResult::error(vec![ContentBlock::json(
            space.label(error_json(&error)),
        )?])),
    }
}

impl PlecServer {
    pub fn new(space: ActiveSpace) -> Self {
        let agent = Agent::new();
        agent.sign(&space.workspace);
        let notifier = Arc::new(ToolListNotifier {
            peer: Mutex::new(None),
            runtime: tokio::runtime::Handle::try_current().ok(),
        });
        space.workspace.subscribe(notifier.clone());
        Self {
            active: Arc::new(RwLock::new(space)),
            arxiv: Arc::new(ArxivClient::default()),
            agent,
            notifier,
            tool_router: Self::tool_router() + Self::project_tools(),
            prompt_router: Self::prompt_router(),
        }
    }

    fn described_tools(&self) -> Vec<Tool> {
        let space = current(&self.active).workspace.space_description();
        self.tool_router
            .list_all()
            .into_iter()
            .map(|tool| described_tool(tool, &space))
            .collect()
    }

    pub(crate) async fn answer(
        &self,
        work: impl FnOnce(&Workspace, &ArxivClient) -> PlecResult<Value> + Send + 'static,
    ) -> Result<CallToolResult, ErrorData> {
        let active = Arc::clone(&self.active);
        let arxiv = Arc::clone(&self.arxiv);
        let (space, outcome) = tokio::task::spawn_blocking(move || {
            let space = current(&active);
            let outcome = work(&space.workspace, &arxiv);
            (space, outcome)
        })
        .await
        .map_err(storage_task_failed)?;
        tool_result(&space, outcome)
    }
}

fn spaces_json(active: &ActiveSpace) -> Value {
    let settings = load_settings();
    let mut spaces = settings.known_spaces();
    if !spaces
        .iter()
        .any(|space| same_folder(&space.path, &active.path))
    {
        spaces.push(Space {
            name: active.name.clone(),
            path: active.path.clone(),
        });
    }
    let listed: Vec<Value> = spaces
        .iter()
        .map(|space| {
            json!({
                "name": space.name,
                "path": space.path.display().to_string(),
                "current": same_folder(&space.path, &active.path),
                "shown_in_app": settings
                    .vault_path
                    .as_deref()
                    .is_some_and(|shown| same_folder(shown, &space.path)),
                "available": space.path.is_dir(),
            })
        })
        .collect();
    json!({ "spaces": listed })
}

fn switched_space(reference: &str) -> PlecResult<ActiveSpace> {
    let settings = load_settings();
    let space = find_space(&settings, reference).ok_or_else(|| {
        let names: Vec<String> = settings
            .known_spaces()
            .into_iter()
            .map(|space| space.name)
            .collect();
        PlecError::not_found(format!(
            "space '{}', available spaces: {}",
            reference.trim(),
            names.join(", ")
        ))
    })?;
    if !space.path.is_dir() {
        return Err(PlecError::not_found(format!(
            "the folder of the space '{}'",
            space.name
        )));
    }
    ActiveSpace::open(space.path, false)
}

fn definitions_of(workspace: &Workspace, object_type: &ObjectType) -> Vec<FieldDefinition> {
    workspace
        .space_description()
        .fields_of(object_type)
        .to_vec()
}

fn create_one(workspace: &Workspace, object: crate::params::NewObject) -> PlecResult<Value> {
    let object_type = workspace.resolve_type(&object.object_type.0)?;
    let definitions = definitions_of(workspace, &object_type);
    let draft = ObjectDraft {
        object_type,
        title: object.title,
        fields: field_map(object.fields, &definitions)?,
        tags: object.tags,
        body: object.body.unwrap_or_default(),
        relations: Vec::new(),
    };
    workspace
        .create_object(draft)
        .map(|detail| brief_json(&detail))
}

#[tool_router]
impl PlecServer {
    #[tool(
        description = "List the spaces registered in the Plec app. Each space is a separate knowledge base for one project. Shows which one you are working in and which one the app is showing."
    )]
    async fn list_spaces(&self) -> Result<CallToolResult, ErrorData> {
        let active = Arc::clone(&self.active);
        let (space, listing) = tokio::task::spawn_blocking(move || {
            let space = current(&active);
            let listing = spaces_json(&space);
            (space, listing)
        })
        .await
        .map_err(storage_task_failed)?;
        tool_result(&space, Ok(listing))
    }

    #[tool(
        description = "Work in another space from now on, chosen by name or folder. Ids and revisions from the previous space no longer apply."
    )]
    async fn switch_space(
        &self,
        Parameters(parameters): Parameters<SwitchSpaceParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        let active = Arc::clone(&self.active);
        let agent = self.agent.clone();
        let notifier = Arc::clone(&self.notifier);
        let (space, outcome) =
            tokio::task::spawn_blocking(move || match switched_space(&parameters.space) {
                Ok(opened) => {
                    agent.sign(&opened.workspace);
                    opened.workspace.subscribe(notifier.clone());
                    notifier.notify();
                    let counts = opened.workspace.counts();
                    *active.write().unwrap_or_else(PoisonError::into_inner) = opened.clone();
                    let summary = counts.map(|counts| {
                        json!({
                            "switched": true,
                            "path": opened.path.display().to_string(),
                            "counts": counts,
                        })
                    });
                    (opened, summary)
                }
                Err(error) => (current(&active), Err(error)),
            })
            .await
            .map_err(storage_task_failed)?;
        tool_result(&space, outcome)
    }

    #[tool(
        description = "Full-text search across titles, bodies, fields and tags. Returns id, type, title and a snippet for each hit."
    )]
    async fn search(
        &self,
        Parameters(parameters): Parameters<SearchParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let object_types: Vec<ObjectType> = parameters
                .types
                .iter()
                .map(|kind| workspace.resolve_type(&kind.0))
                .collect::<PlecResult<_>>()?;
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
            let object_type = parameters
                .object_type
                .map(|kind| workspace.resolve_type(&kind.0))
                .transpose()?;
            let field_filters = parameters
                .filters
                .into_iter()
                .map(|(name, value)| {
                    Ok(FieldFilter {
                        value: filter_value(&name, value)?,
                        name,
                    })
                })
                .collect::<PlecResult<Vec<_>>>()?;
            let page = workspace.list_objects(&ListQuery {
                object_type,
                direction: parameters.direction,
                tag: parameters.tag,
                status: parameters.status,
                stance: parameters.stance,
                sort: parameters.sort.map(Into::into).unwrap_or_default(),
                descending: parameters.descending,
                limit,
                offset,
                field_filters,
                sort_field: parameters.sort_field,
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
                return Err(PlecError::invalid(format!(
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
        description = "Import a paper from arXiv by link or identifier. Fills title, authors, year, abstract and url. Returns the existing paper instead of creating a duplicate. Set download_pdf to also fetch its PDF."
    )]
    async fn import_arxiv(
        &self,
        Parameters(parameters): Parameters<ImportArxivParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, arxiv| {
            import_arxiv_answer(
                workspace,
                arxiv.source()?,
                &parameters.reference,
                parameters.download_pdf,
            )
        })
        .await
    }

    #[tool(
        description = "Import a paper by DOI or DOI link, for example 10.1145/3635636.3656204 or https://doi.org/10.1145/3635636.3656204. arXiv links and identifiers are accepted too. Fills title, authors, year, venue, url and abstract. Returns the existing paper instead of creating a duplicate."
    )]
    async fn import_doi(
        &self,
        Parameters(parameters): Parameters<ImportDoiParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, sources| {
            let outcome = workspace.import_reference(
                sources.source()?,
                sources.doi_source()?,
                &parameters.reference,
            )?;
            Ok(json!({
                "created": outcome.created,
                "object": saved_json(&outcome.object),
            }))
        })
        .await
    }

    #[tool(
        description = "Import papers from BibTeX text. Entries that match an existing paper by DOI, arXiv identifier or title are not duplicated. Returns what was created, what already existed and which entries failed."
    )]
    async fn import_bibtex(
        &self,
        Parameters(parameters): Parameters<ImportBibtexParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let import = workspace.import_bibtex(&parameters.bibtex)?;
            let brief = |summaries: &[plec_core::ObjectSummary]| -> Vec<Value> {
                summaries
                    .iter()
                    .map(|summary| json!({"id": summary.id, "title": summary.title}))
                    .collect()
            };
            Ok(json!({
                "created": brief(&import.created),
                "existing": brief(&import.existing),
                "failed": import.failed,
            }))
        })
        .await
    }

    #[tool(
        description = "Export papers as BibTeX. Pass the ids of the papers, or nothing to export every paper in the space."
    )]
    async fn export_bibtex(
        &self,
        Parameters(parameters): Parameters<ExportBibtexParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let bibtex = workspace.export_bibtex(parameters.ids.as_deref())?;
            Ok(json!({
                "count": bibtex.matches("\n@").count() + usize::from(bibtex.starts_with('@')),
                "bibtex": bibtex,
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
            let definitions = workspace
                .object_summary(&parameters.id)?
                .map(|summary| definitions_of(workspace, &summary.object_type))
                .unwrap_or_default();
            let patch = ObjectPatch {
                title: parameters.title,
                fields: field_patch(parameters.fields, &definitions)?,
                tags: parameters.tags,
                body: parameters.body,
            };
            if patch.is_empty() {
                return Err(PlecError::invalid(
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

    #[tool(
        description = "Describe this space: its object types in tab order with id, name, folder, icon, color, default view, field definitions and object counts, plus any problem in space.yaml. Use the type ids with the other tools."
    )]
    async fn describe_space(&self) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            let state = workspace.space();
            let counts = workspace.type_counts()?;
            Ok(describe_space_json(&state, &counts))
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
                return Err(PlecError::invalid(format!(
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
#[prompt_handler(router = self.prompt_router)]
impl ServerHandler for PlecServer {
    fn get_info(&self) -> ServerConfig {
        let space = current(&self.active).workspace.space_description();
        ServerConfig::new(
            ServerCapabilities::builder()
                .enable_tools()
                .enable_tool_list_changed()
                .enable_prompts()
                .build(),
        )
        .with_server_info(Implementation::new(SERVER_NAME, env!("CARGO_PKG_VERSION")))
        .with_instructions(instructions_for(&space))
    }

    async fn list_tools(
        &self,
        _request: Option<PaginatedRequestParams>,
        context: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        let supports_cache_hints = context
            .protocol_version()
            .is_some_and(|version| version >= ProtocolVersion::V_2026_07_28);
        Ok(ListToolsResult {
            result_type: Some(ResultType::COMPLETE),
            tools: self.described_tools(),
            meta: None,
            next_cursor: None,
            ttl_ms: supports_cache_hints.then_some(0),
            cache_scope: supports_cache_hints.then_some(rmcp::model::CacheScope::Public),
        })
    }

    fn get_tool(&self, name: &str) -> Option<Tool> {
        self.described_tools()
            .into_iter()
            .find(|tool| tool.name == name)
    }

    async fn initialize(
        &self,
        request: InitializeRequestParams,
        context: RequestContext<RoleServer>,
    ) -> Result<InitializeResult, ErrorData> {
        self.agent.introduce(&request.client_info);
        self.agent.sign(&current(&self.active).workspace);
        context.peer.set_peer_info(request.clone());
        *self
            .notifier
            .peer
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = Some(context.peer.clone());
        self.negotiate_initialize(&request)
    }
}
