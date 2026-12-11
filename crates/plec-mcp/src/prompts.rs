use rmcp::handler::server::wrapper::Parameters;
use rmcp::model::{PromptMessage, Role};
use rmcp::{prompt, prompt_router};
use schemars::JsonSchema;
use serde::Deserialize;

use crate::server::PlecServer;

const COMMON_RULES: &str = "\
Work in the space named in the `space` field of the answers. If an answer carries a `notice` about \
another space, stop and ask which space is meant. Do not write or rewrite the body of a concept \
or an idea. Before changing anything, say what you are going to change and wait for a yes, unless \
the step says otherwise. Answer in the language the user writes in.";

#[derive(Debug, Deserialize, JsonSchema)]
pub struct ReadingListArguments {
    #[schemars(
        description = "arXiv links or identifiers and DOIs, separated by spaces, commas or new lines."
    )]
    pub references: String,
    #[schemars(description = "Title of the direction to file the papers under. Optional.")]
    pub direction: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PaperArguments {
    #[schemars(description = "Title or id of the paper.")]
    pub paper: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct DirectionArguments {
    #[schemars(description = "Title of the direction.")]
    pub direction: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct TopicArguments {
    #[schemars(description = "A topic, a title or a tag to start from. Optional.")]
    pub topic: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct MapProjectArguments {
    #[schemars(
        description = "A folder or an area of the code to map first, for example crates/sync. Optional."
    )]
    pub focus: Option<String>,
}

fn request(steps: &str) -> Vec<PromptMessage> {
    vec![PromptMessage::new_text(
        Role::User,
        format!("{steps}\n\n{COMMON_RULES}"),
    )]
}

fn named(label: &str, value: Option<&str>) -> String {
    match value.map(str::trim).filter(|value| !value.is_empty()) {
        Some(value) => format!("{label}: {value}"),
        None => format!("{label}: not given"),
    }
}

#[prompt_router(vis = "pub(crate)")]
impl PlecServer {
    #[prompt(
        name = "weekly_review",
        description = "Sum up what changed in the space this week and what deserves attention next."
    )]
    async fn weekly_review(&self) -> Vec<PromptMessage> {
        request(
            "Prepare a weekly review of my Plec space.\n\
             1. Call list_objects for each type sorted by `updated`, descending, and keep what \
             changed in the last seven days.\n\
             2. Call list_objects for papers with status `to_read` and with status `reading`.\n\
             3. Call list_objects for ideas with status `raw`.\n\
             4. Report: what was added or changed this week grouped by direction, which papers \
             are waiting to be read (oldest first), which raw ideas have no relations yet, and \
             three concrete next steps.\n\
             This is a read-only review. Change nothing.",
        )
    }

    #[prompt(
        name = "challenge_hypothesis",
        description = "Look for evidence against the main hypothesis and for gaps in its support."
    )]
    async fn challenge_hypothesis(&self) -> Vec<PromptMessage> {
        request(
            "Stress-test my main hypothesis.\n\
             1. Call get_board for `Hypothesis` and read the hypothesis card with get_object.\n\
             2. Call list_objects for papers with stance `contradicts`, then `supports`, then \
             `unknown`, and read the abstract of each with get_object when it matters.\n\
             3. Report: the strongest evidence against the hypothesis, claims in it that no paper \
             supports yet, papers marked `unknown` that look relevant and which way they lean, \
             and what kind of paper would settle the open points.\n\
             4. Offer to set stances, add relations and place cards on the Hypothesis board, and \
             do it only for the items I confirm.",
        )
    }

    #[prompt(
        name = "import_reading_list",
        description = "Import a list of papers and file them under a direction with status to_read."
    )]
    async fn import_reading_list(
        &self,
        Parameters(arguments): Parameters<ReadingListArguments>,
    ) -> Vec<PromptMessage> {
        request(&format!(
            "Import this reading list into my Plec space.\n\
             References:\n{}\n{}\n\
             1. Split the references. Use import_arxiv for arXiv links and identifiers and \
             import_doi for DOIs. Both return the existing paper instead of creating a duplicate.\n\
             2. For each imported paper call update_object to set status `to_read` and, when a \
             direction is given, add it to `directions`. If the direction does not exist, ask \
             before creating it.\n\
             3. Report a short table: title, year, created or already present, and any reference \
             that failed with the reason.\n\
             Importing and setting these two fields needs no confirmation.",
            arguments.references.trim(),
            named("Direction", arguments.direction.as_deref()),
        ))
    }

    #[prompt(
        name = "triage_inbox",
        description = "Go through captured items tagged inbox and file each one."
    )]
    async fn triage_inbox(&self) -> Vec<PromptMessage> {
        request(
            "Help me empty the inbox of my Plec space.\n\
             1. Call list_objects with tag `inbox`.\n\
             2. For each item read it with get_object and search for related objects.\n\
             3. Propose for each item: directions, tags, relations to existing objects, and for \
             ideas a pipeline stage. Show the proposals as one list.\n\
             4. After I confirm, apply them with update_object and link_objects, and remove the \
             `inbox` tag from each item you filed. Leave the body of every item as it is.",
        )
    }

    #[prompt(
        name = "fill_paper_fields",
        description = "Fill in method, metric, stance and directions of one paper from its abstract."
    )]
    async fn fill_paper_fields(
        &self,
        Parameters(arguments): Parameters<PaperArguments>,
    ) -> Vec<PromptMessage> {
        request(&format!(
            "Fill in the fields of a paper in my Plec space.\n\
             {}\n\
             1. Find it with search and read it with get_object.\n\
             2. Read the hypothesis card on the `Hypothesis` board to know what stance is measured \
             against.\n\
             3. From the abstract and the fields that are already there, propose `method`, \
             `metric`, `stance` and `directions` (only existing directions). Say what the abstract \
             does not let you decide and leave those fields alone.\n\
             4. After I confirm, write them with update_object. Do not touch the body.",
            named("Paper", Some(&arguments.paper)),
        ))
    }

    #[prompt(
        name = "arrange_pipeline",
        description = "Put ideas on the Pipeline board in the sections of their stages."
    )]
    async fn arrange_pipeline(&self) -> Vec<PromptMessage> {
        request(
            "Arrange the Pipeline board of my Plec space.\n\
             1. Call get_board for `Pipeline` and list_objects for ideas.\n\
             2. For every idea that has a `pipeline_stage` and is not on the board, add it with \
             add_to_board, passing the stage as `section` and no coordinates.\n\
             3. For ideas on the board that sit in a section different from their stage, list \
             them and ask whether the stage or the position is right.\n\
             4. List ideas without a stage and suggest one for each, without setting it.\n\
             Adding missing cards in step 2 needs no confirmation.",
        )
    }

    #[prompt(
        name = "find_connections",
        description = "Find objects that belong together but are not linked yet."
    )]
    async fn find_connections(
        &self,
        Parameters(arguments): Parameters<TopicArguments>,
    ) -> Vec<PromptMessage> {
        request(&format!(
            "Find missing connections in my Plec space.\n\
             {}\n\
             1. With a starting point, search for it and read the matching objects. Without one, \
             take the twenty most recently updated objects.\n\
             2. For each, search for its key terms and look at objects that mention the same \
             concepts but share no relation and no link with it.\n\
             3. Propose relations as a list: source, relation type (relates_to, supports, \
             contradicts, builds_on, part_of), target, and one sentence of why.\n\
             4. Create with link_objects only the relations I confirm.",
            named("Starting point", arguments.topic.as_deref()),
        ))
    }

    #[prompt(
        name = "map_project",
        description = "Read a code project once and fill the memory of this project space: Overview, Modules, Decisions and Terms, each note small, with sources and checked against the current commit."
    )]
    async fn map_project(
        &self,
        Parameters(arguments): Parameters<MapProjectArguments>,
    ) -> Vec<PromptMessage> {
        request(&format!(
            "Map the code project of this Plec space into its memory, so that later sessions \
             start from a short brief instead of re-reading the code.\n\
             {}\n\
             1. Call project_brief and describe_space. If the memory already has notes, extend \
             them instead of writing duplicates, and call stale_notes to see which ones to \
             refresh. If the brief says the code folder is not set or missing, stop and tell me.\n\
             2. Read the project once, from the top down: the README and other docs, the build \
             files and manifests, the folder layout, the entry points and the main modules. Open \
             only the files you need to understand each part.\n\
             3. Propose the notes as one list, each with a title, its type and its sources, and \
             wait for my yes:\n\
             - Overview: what the project is, how to build, run and test it, and its \
             architecture in a few paragraphs.\n\
             - Modules: one note per module, package or major folder.\n\
             - Decisions: one note per architectural decision you can see in the code, with why \
             it was made and its status.\n\
             - Terms: one note per word of the project's own vocabulary, with its aliases.\n\
             4. Create the notes with create_object, up to twenty per call. Keep every note \
             small: a few short paragraphs about what the part does, where it lives, how it \
             connects to the rest and what to watch out for. Write one note per module or \
             decision, never one large note about everything. Link related notes with [[Title]]. \
             Do not copy code into the notes; describe it and point to the files.\n\
             5. Give every note `sources`: paths relative to the code folder, as files, folders \
             or simple globs such as src/**/*.rs. Name the few files a note really describes. A \
             note without sources can never be found stale.\n\
             6. After you have checked a note against its sources, call mark_verified with its \
             id. It records the current commit, so later sessions learn which notes went stale.\n\
             7. Finish with record_session: two or three sentences about what you mapped, and \
             the ids of the notes you created.",
            named("Start with", arguments.focus.as_deref()),
        ))
    }

    #[prompt(
        name = "literature_table",
        description = "Build a comparison table of the papers in one direction."
    )]
    async fn literature_table(
        &self,
        Parameters(arguments): Parameters<DirectionArguments>,
    ) -> Vec<PromptMessage> {
        request(&format!(
            "Build a literature comparison table from my Plec space.\n\
             {}\n\
             1. Call list_objects for papers with this direction, sorted by year.\n\
             2. Read each paper with get_object.\n\
             3. Answer with a Markdown table: title, year, method, metric, stance, status. Mark \
             empty fields with a dash and list under the table which papers need their fields \
             filled.\n\
             This is read-only. Change nothing.",
            named("Direction", Some(&arguments.direction)),
        ))
    }
}
