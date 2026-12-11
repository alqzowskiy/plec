use std::collections::HashSet;

use plec_core::clock::now_timestamp;
use plec_core::project::{SOURCES_FIELD, VERIFIED_FIELD};
use plec_core::workspace::NOT_A_PROJECT;
use plec_core::{
    FieldKind, FieldValue, Freshness, Language, ListQuery, NoteStaleness, ObjectDetail,
    ObjectDraft, ObjectPatch, ObjectSummary, ObjectType, PlecError, PlecResult, ProjectReport,
    RootState, SortKey, StaleReason, TypeDefinition, Workspace,
};
use rmcp::handler::server::wrapper::Parameters;
use rmcp::model::CallToolResult;
use rmcp::{ErrorData, tool, tool_router};
use serde_json::{Map, Value, json};

use crate::params::{
    ObjectIdParameters, ProjectBriefParameters, RecallParameters, RecordSessionParameters,
};
use crate::server::PlecServer;

pub const SESSION_LOG: &str = "Session log";

const DEFAULT_BRIEF_TOKENS: u32 = 2000;
const SMALLEST_BRIEF_TOKENS: u32 = 200;
const LARGEST_BRIEF_TOKENS: u32 = 20_000;
const CHARACTERS_PER_TOKEN: usize = 4;
const OMISSION_RESERVE: usize = 90;
const DEFAULT_RECALL: u32 = 5;
const LARGEST_RECALL: u32 = 20;
const RECALL_CHARACTERS: usize = 700;
const SENTENCE_CHARACTERS: usize = 200;
const LAST_SESSION_CHARACTERS: usize = 400;
const OVERVIEW_TYPE: &str = "overview";
const TASK_TYPE: &str = "task";
const STATUS_FIELD: &str = "status";
const DONE: &str = "done";

fn project_report(workspace: &Workspace) -> PlecResult<ProjectReport> {
    workspace
        .project_report()?
        .ok_or_else(|| PlecError::invalid(NOT_A_PROJECT))
}

fn length(text: &str) -> usize {
    text.chars().count()
}

pub fn shortened(text: &str, limit: usize) -> (String, bool) {
    let text = text.trim();
    if length(text) <= limit {
        return (text.to_owned(), false);
    }
    let cut: String = text.chars().take(limit.saturating_sub(1)).collect();
    let kept = match cut.rfind(char::is_whitespace) {
        Some(position) if position > cut.len() / 2 => &cut[..position],
        _ => cut.as_str(),
    };
    (format!("{}…", kept.trim_end()), true)
}

fn without_list_marker(line: &str) -> &str {
    let line = line.trim_start_matches('>').trim_start();
    for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ "] {
        if let Some(rest) = line.strip_prefix(marker) {
            return rest;
        }
    }
    let digits = line.chars().take_while(char::is_ascii_digit).count();
    match line[digits..].strip_prefix(". ") {
        Some(rest) if digits > 0 => rest,
        _ => line,
    }
}

pub fn first_sentence(markdown: &str) -> String {
    let mut paragraph: Vec<&str> = Vec::new();
    let mut fenced = false;
    for line in markdown.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
            if !paragraph.is_empty() {
                break;
            }
            fenced = !fenced;
            continue;
        }
        let skipped = fenced
            || trimmed.is_empty()
            || trimmed.starts_with('#')
            || trimmed.starts_with('|')
            || trimmed.starts_with("<!--")
            || trimmed
                .chars()
                .all(|character| matches!(character, '-' | '*' | '_' | '=' | ' '));
        if skipped {
            if !paragraph.is_empty() {
                break;
            }
            continue;
        }
        let content = without_list_marker(trimmed).trim();
        if !content.is_empty() {
            paragraph.push(content);
        }
    }
    let text = paragraph.join(" ");
    let characters: Vec<(usize, char)> = text.char_indices().collect();
    let end = characters
        .iter()
        .enumerate()
        .find_map(|(at, (index, character))| {
            let closes = matches!(*character, '.' | '!' | '?' | '。');
            let followed_by_space = characters
                .get(at + 1)
                .is_none_or(|(_, next)| next.is_whitespace());
            (closes && followed_by_space && at > 0).then_some(index + character.len_utf8())
        });
    let sentence = end.map_or(text.as_str(), |end| &text[..end]);
    shortened(sentence, SENTENCE_CHARACTERS).0
}

pub fn last_entry(body: &str) -> Option<String> {
    let start = body
        .match_indices("\n## ")
        .map(|(index, _)| index + 1)
        .last()
        .or_else(|| body.starts_with("## ").then_some(0))?;
    let entry = body[start..].trim();
    let mut lines = entry.lines();
    let heading = lines.next()?.trim_start_matches('#').trim();
    let rest: Vec<&str> = lines
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect();
    Some(format!("{heading}: {}", rest.join(" ")))
}

struct Budget {
    left: usize,
    exhausted: bool,
}

impl Budget {
    fn take(&mut self, text: &str) -> bool {
        let size = length(text);
        if !self.exhausted && size <= self.left {
            self.left -= size;
            true
        } else {
            self.exhausted = true;
            false
        }
    }
}

fn objects_of(workspace: &Workspace, object_type: &ObjectType) -> PlecResult<Vec<ObjectSummary>> {
    Ok(workspace
        .list_objects(&ListQuery {
            object_type: Some(object_type.clone()),
            sort: SortKey::Title,
            limit: 0,
            ..ListQuery::default()
        })?
        .items)
}

fn is_session_log(summary: &ObjectSummary) -> bool {
    summary.title.trim().eq_ignore_ascii_case(SESSION_LOG)
}

fn status_marker(definition: &TypeDefinition, summary: &ObjectSummary) -> String {
    let Some(field) = definition
        .field(STATUS_FIELD)
        .filter(|field| field.kind == FieldKind::Choice)
    else {
        return String::new();
    };
    match summary
        .fields
        .get(STATUS_FIELD)
        .and_then(FieldValue::as_text)
    {
        Some(value) if Some(value) != field.default_choice.as_deref() => format!(" [{value}]"),
        _ => String::new(),
    }
}

fn open_tasks(workspace: &Workspace) -> PlecResult<Option<usize>> {
    let Some(task) = workspace.space_description().resolve_type(TASK_TYPE) else {
        return Ok(None);
    };
    Ok(Some(
        objects_of(workspace, &task)?
            .iter()
            .filter(|summary| {
                summary
                    .fields
                    .get(STATUS_FIELD)
                    .and_then(FieldValue::as_text)
                    != Some(DONE)
            })
            .count(),
    ))
}

fn hints(report: &ProjectReport, memory_is_empty: bool) -> Vec<String> {
    let status = &report.status;
    let mut hints = Vec::new();
    match status.root_state {
        RootState::NotSet => hints.push(
            "The code folder of this project is not set, so staleness is unknown. Ask the user \
             to choose it in Plec, Settings, Spaces, or to set project.root in space.yaml."
                .to_owned(),
        ),
        RootState::Missing | RootState::NotAFolder => hints.push(format!(
            "The code folder {} cannot be found, so staleness is unknown. Ask the user to \
             choose it again in Plec, Settings, Spaces.",
            status.path.as_deref().unwrap_or_default()
        )),
        RootState::Ready => {
            if report
                .notes
                .iter()
                .any(|note| note.reason == Some(StaleReason::GitUnavailable))
            {
                hints.push(
                    "git is not installed or did not answer, so staleness is unknown.".to_owned(),
                );
            }
        }
    }
    if memory_is_empty {
        hints.push(
            "The memory is empty. Use the map_project prompt to read the project once and fill it."
                .to_owned(),
        );
    }
    if status.stale > 0 {
        let count = if status.stale == 1 {
            "1 note is stale".to_owned()
        } else {
            format!("{} notes are stale", status.stale)
        };
        hints.push(format!(
            "{count}. Call stale_notes, re-read only the changed files, update those notes and \
             call mark_verified for each."
        ));
    }
    hints
}

fn insert_hints(answer: &mut Value, hints: Vec<String>) {
    if let Value::Object(object) = answer
        && !hints.is_empty()
    {
        object.insert("hint".to_owned(), Value::from(hints.join(" ")));
    }
}

pub fn brief(workspace: &Workspace, max_tokens: Option<u32>) -> PlecResult<Value> {
    let report = project_report(workspace)?;
    let description = workspace.space_description();
    let tokens = max_tokens
        .unwrap_or(DEFAULT_BRIEF_TOKENS)
        .clamp(SMALLEST_BRIEF_TOKENS, LARGEST_BRIEF_TOKENS);
    let total = tokens as usize * CHARACTERS_PER_TOKEN;
    let stale: HashSet<&str> = report
        .notes
        .iter()
        .filter(|note| note.is_stale())
        .map(|note| note.id.as_str())
        .collect();
    let stale_mark = |id: &str| if stale.contains(id) { " (stale)" } else { "" };

    let (logs, overviews): (Vec<ObjectSummary>, Vec<ObjectSummary>) =
        match description.resolve_type(OVERVIEW_TYPE) {
            Some(overview) => objects_of(workspace, &overview)?
                .into_iter()
                .partition(is_session_log),
            None => (Vec::new(), Vec::new()),
        };
    let mut groups: Vec<(&TypeDefinition, Vec<ObjectSummary>)> = Vec::new();
    for definition in &description.types {
        if matches!(definition.id.as_str(), OVERVIEW_TYPE | TASK_TYPE) {
            continue;
        }
        let items = objects_of(workspace, &definition.id)?;
        if !items.is_empty() {
            groups.push((definition, items));
        }
    }
    let memory_is_empty = overviews.is_empty() && groups.is_empty();

    let mut text = String::new();
    let mut truncated = false;
    let room = total.saturating_sub(OMISSION_RESERVE);
    let mut budget = Budget {
        left: if groups.is_empty() {
            room
        } else {
            room * 3 / 5
        },
        exhausted: false,
    };
    for summary in &overviews {
        let heading = format!("# {}{}\n", summary.title, stale_mark(&summary.id));
        if !budget.take(&heading) {
            truncated = true;
            break;
        }
        text.push_str(&heading);
        let detail = workspace.get_object(&summary.id)?;
        let (body, cut) = shortened(&detail.body, budget.left.saturating_sub(2));
        if budget.take(&format!("{body}\n\n")) {
            if !body.is_empty() {
                text.push_str(&body);
                text.push('\n');
            }
            text.push('\n');
        }
        if cut || budget.exhausted {
            truncated = true;
            break;
        }
    }
    let mut budget = Budget {
        left: room.saturating_sub(length(&text)),
        exhausted: false,
    };
    if let Some(log) = logs.first() {
        let detail = workspace.get_object(&log.id)?;
        if let Some(entry) = last_entry(&detail.body) {
            let line = format!(
                "Last session, {}\n\n",
                shortened(&entry, LAST_SESSION_CHARACTERS).0
            );
            if budget.take(&line) {
                text.push_str(&line);
            }
        }
    }
    let mut omitted = 0usize;
    for (definition, items) in &groups {
        let heading = format!("## {}\n", definition.display_name(Language::English));
        let mut started = false;
        for summary in items {
            if budget.exhausted {
                omitted += 1;
                continue;
            }
            let detail = workspace.get_object(&summary.id)?;
            let sentence = first_sentence(&detail.body);
            let line = format!(
                "- {}{}{}{}\n",
                summary.title,
                status_marker(definition, summary),
                stale_mark(&summary.id),
                if sentence.is_empty() {
                    String::new()
                } else {
                    format!(": {sentence}")
                }
            );
            let needed = if started {
                line.clone()
            } else {
                format!("{heading}{line}")
            };
            if budget.take(&needed) {
                text.push_str(&needed);
                started = true;
            } else {
                omitted += 1;
            }
        }
        if started {
            text.push('\n');
        }
    }
    if omitted > 0 {
        truncated = true;
        text.push_str(&format!(
            "…and {omitted} more notes left out to fit the budget. Use recall to find them.\n"
        ));
    }
    if memory_is_empty && text.is_empty() {
        text.push_str("This project memory is empty.\n");
    }
    let status = &report.status;
    let mut answer = json!({
        "root": status.root,
        "path": status.path,
        "root_state": status.root_state,
        "is_git": status.is_git,
        "head": status.head,
        "branch": status.branch,
        "notes": status.notes,
        "stale_notes": status.stale,
        "unknown_notes": status.unknown,
        "open_tasks": open_tasks(workspace)?,
        "brief": text.trim_end(),
        "truncated": truncated,
    });
    insert_hints(&mut answer, hints(&report, memory_is_empty));
    Ok(answer)
}

fn staleness_into(object: &mut Map<String, Value>, note: &NoteStaleness) {
    object.insert("sources".to_owned(), json!(note.source_paths()));
    object.insert("state".to_owned(), json!(note.state));
    if let Some(reason) = note.reason {
        object.insert("reason".to_owned(), json!(reason));
    }
    let changed = note.changed();
    if !changed.is_empty() {
        object.insert("changed".to_owned(), json!(changed));
    }
    let missing = note.missing();
    if !missing.is_empty() {
        object.insert("missing".to_owned(), json!(missing));
    }
    object.insert("verified".to_owned(), json!(note.verified));
}

fn recalled_json(detail: &ObjectDetail, staleness: Option<&NoteStaleness>) -> Value {
    let (excerpt, trimmed) = shortened(&detail.body, RECALL_CHARACTERS);
    let fields: Map<String, Value> = detail
        .fields
        .iter()
        .filter(|(name, _)| !matches!(name.as_str(), SOURCES_FIELD | VERIFIED_FIELD))
        .map(|(name, value)| (name.clone(), json!(value)))
        .collect();
    let mut object = Map::new();
    object.insert("id".to_owned(), Value::from(detail.id.as_str()));
    object.insert("type".to_owned(), json!(detail.object_type));
    object.insert("title".to_owned(), Value::from(detail.title.as_str()));
    object.insert("path".to_owned(), Value::from(detail.path.as_str()));
    object.insert("revision".to_owned(), Value::from(detail.revision.as_str()));
    object.insert("excerpt".to_owned(), Value::from(excerpt));
    object.insert("trimmed".to_owned(), Value::from(trimmed));
    if !fields.is_empty() {
        object.insert("fields".to_owned(), Value::Object(fields));
    }
    if !detail.tags.is_empty() {
        object.insert("tags".to_owned(), json!(detail.tags));
    }
    match staleness {
        Some(note) => staleness_into(&mut object, note),
        None => {
            if let Some(sources) = detail.fields.get(SOURCES_FIELD) {
                object.insert("sources".to_owned(), json!(sources));
            }
        }
    }
    Value::Object(object)
}

pub fn recall(workspace: &Workspace, topic: &str, limit: Option<u32>) -> PlecResult<Value> {
    let report = project_report(workspace)?;
    let topic = topic.trim();
    if topic.is_empty() {
        return Err(PlecError::invalid(
            "the topic is empty, say what you are looking for",
        ));
    }
    let limit = limit.unwrap_or(DEFAULT_RECALL).clamp(1, LARGEST_RECALL);
    let wanted = limit as usize;
    let mut ids: Vec<String> = workspace
        .search(topic, &[], limit)?
        .into_iter()
        .map(|hit| hit.id)
        .collect();
    if ids.len() < wanted {
        for hit in workspace.search_any(topic, &[], limit * 3)? {
            if ids.len() >= wanted {
                break;
            }
            if !ids.contains(&hit.id) {
                ids.push(hit.id);
            }
        }
    }
    let notes: Vec<Value> = ids
        .iter()
        .map(|id| {
            workspace
                .get_object(id)
                .map(|detail| recalled_json(&detail, report.note(id)))
        })
        .collect::<PlecResult<_>>()?;
    Ok(json!({
        "topic": topic,
        "count": notes.len(),
        "notes": notes,
    }))
}

pub fn stale_notes(workspace: &Workspace) -> PlecResult<Value> {
    let report = project_report(workspace)?;
    let notes: Vec<Value> = report
        .notes
        .iter()
        .filter(|note| note.is_stale())
        .map(|note| {
            let mut object = Map::new();
            object.insert("id".to_owned(), Value::from(note.id.as_str()));
            object.insert("type".to_owned(), json!(note.object_type));
            object.insert("title".to_owned(), Value::from(note.title.as_str()));
            object.insert("path".to_owned(), Value::from(note.path.as_str()));
            staleness_into(&mut object, note);
            object.remove("state");
            Value::Object(object)
        })
        .collect();
    let status = &report.status;
    let mut answer = json!({
        "count": notes.len(),
        "notes": notes,
        "unknown": status.unknown,
        "root_state": status.root_state,
        "is_git": status.is_git,
        "head": status.head,
    });
    insert_hints(&mut answer, hints(&report, false));
    Ok(answer)
}

pub fn mark_verified(workspace: &Workspace, id: &str) -> PlecResult<Value> {
    let detail = workspace.mark_verified(id)?;
    let after = workspace.note_staleness(&detail.id)?;
    let mut answer = json!({
        "id": detail.id,
        "title": detail.title,
        "path": detail.path,
        "revision": detail.revision,
        "verified": detail.fields.get(VERIFIED_FIELD),
        "state": after.as_ref().map(|note| note.state),
    });
    if let Some(note) = after.filter(|note| note.state == Freshness::Stale)
        && let Value::Object(object) = &mut answer
    {
        object.insert("changed".to_owned(), json!(note.changed()));
        object.insert(
            "hint".to_owned(),
            Value::from(
                "Some sources changed after this note was last saved. Re-read them, update the \
                 note and mark it again.",
            ),
        );
    }
    Ok(answer)
}

fn link_of(workspace: &Workspace, reference: &str) -> PlecResult<String> {
    let id = match workspace.object_summary(reference)? {
        Some(summary) => summary.id,
        None => workspace
            .resolve_link(reference)?
            .map(|found| found.id)
            .ok_or_else(|| PlecError::not_found(format!("note '{reference}'")))?,
    };
    let target = workspace
        .link_target(&id)?
        .ok_or_else(|| PlecError::not_found(format!("note '{reference}'")))?;
    Ok(format!("[[{target}]]"))
}

fn session_heading() -> String {
    let stamp = now_timestamp();
    match (stamp.get(..10), stamp.get(11..16)) {
        (Some(date), Some(time)) => format!("{date} {time} UTC"),
        _ => stamp,
    }
}

pub fn record_session(workspace: &Workspace, summary: &str, notes: &[String]) -> PlecResult<Value> {
    let description = workspace.space_description();
    if description.project.is_none() {
        return Err(PlecError::invalid(NOT_A_PROJECT));
    }
    let summary = summary.trim();
    if summary.is_empty() {
        return Err(PlecError::invalid(
            "the summary is empty, say what this session did",
        ));
    }
    let mut links: Vec<String> = Vec::new();
    for reference in notes.iter().map(|reference| reference.trim()) {
        if reference.is_empty() {
            continue;
        }
        let link = link_of(workspace, reference)?;
        if !links.contains(&link) {
            links.push(link);
        }
    }
    let mut entry = format!("## {}\n\n{summary}\n", session_heading());
    if !links.is_empty() {
        entry.push_str(&format!("\nNotes: {}\n", links.join(", ")));
    }
    let overview = description.resolve_type(OVERVIEW_TYPE).ok_or_else(|| {
        PlecError::invalid("this space has no overview type to keep the Session log in")
    })?;
    let existing = objects_of(workspace, &overview)?
        .into_iter()
        .find(is_session_log);
    let appended = |detail: &ObjectDetail| {
        let body = detail.body.trim_end();
        if body.is_empty() {
            entry.clone()
        } else {
            format!("{body}\n\n{entry}")
        }
    };
    let (detail, created) = match existing {
        Some(log) => {
            let current = workspace.get_object(&log.id)?;
            let patch = |detail: &ObjectDetail| ObjectPatch {
                body: Some(appended(detail)),
                ..ObjectPatch::default()
            };
            let saved =
                match workspace.update_object(&current.id, patch(&current), &current.revision) {
                    Err(PlecError::RevisionConflict { .. }) => {
                        let again = workspace.get_object(&current.id)?;
                        workspace.update_object(&again.id, patch(&again), &again.revision)?
                    }
                    outcome => outcome?,
                };
            (saved, false)
        }
        None => {
            let mut draft = ObjectDraft::titled(overview, SESSION_LOG);
            draft.body = entry.clone();
            (workspace.create_object(draft)?, true)
        }
    };
    Ok(json!({
        "id": detail.id,
        "title": detail.title,
        "path": detail.path,
        "revision": detail.revision,
        "created": created,
        "entry": entry,
    }))
}

#[tool_router(router = project_tools, vis = "pub(crate)")]
impl PlecServer {
    #[tool(
        description = "Start every session in a project space here instead of reading the codebase. Returns a short brief of the code project this space remembers: the Overview notes, then one line per module, decision and term, trimmed to max_tokens, plus the number of stale notes and open tasks, the code folder and its current commit."
    )]
    async fn project_brief(
        &self,
        Parameters(parameters): Parameters<ProjectBriefParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| brief(workspace, parameters.max_tokens))
            .await
    }

    #[tool(
        description = "Before reading code about a topic, recall the project notes most relevant to it. Each note comes trimmed, with its sources and whether it is stale. Works in project spaces."
    )]
    async fn recall(
        &self,
        Parameters(parameters): Parameters<RecallParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| recall(workspace, &parameters.topic, parameters.limit))
            .await
    }

    #[tool(
        description = "List the project notes whose source files changed since the note was last checked, with the changed files. Re-read only those files, update the notes and call mark_verified. Works in project spaces."
    )]
    async fn stale_notes(&self) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| stale_notes(workspace))
            .await
    }

    #[tool(
        description = "Mark a project note as checked against the code after comparing it with its sources: sets its verified field to the current git commit. Refused when the code folder is not a git repository."
    )]
    async fn mark_verified(
        &self,
        Parameters(parameters): Parameters<ObjectIdParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| mark_verified(workspace, &parameters.id))
            .await
    }

    #[tool(
        description = "At the end of a session in a project space, append a dated entry with a summary and [[links]] to the notes it touched to the Session log note. Creates the Session log when it is missing."
    )]
    async fn record_session(
        &self,
        Parameters(parameters): Parameters<RecordSessionParameters>,
    ) -> Result<CallToolResult, ErrorData> {
        self.answer(move |workspace, _| {
            record_session(workspace, &parameters.summary, &parameters.notes)
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_sentence_skips_headings_fences_and_list_markers() {
        assert_eq!(
            first_sentence("# Sync\n\nThe sync module merges edits. It also retries."),
            "The sync module merges edits."
        );
        assert_eq!(
            first_sentence("```rust\nfn main() {}\n```\n- Holds the index! Rebuilt on start."),
            "Holds the index!"
        );
        assert_eq!(
            first_sentence("Version 1.5 keeps\nthe cache warm"),
            "Version 1.5 keeps the cache warm"
        );
        assert_eq!(first_sentence("---\n| a | b |\n"), "");
        assert_eq!(
            first_sentence("1. Opens the vault. Then"),
            "Opens the vault."
        );
        let long = "word ".repeat(80);
        assert!(first_sentence(&long).ends_with('…'));
    }

    #[test]
    fn shortening_cuts_at_a_word_and_marks_the_cut() {
        assert_eq!(shortened("  short  ", 10), ("short".to_owned(), false));
        let (cut, trimmed) = shortened("one two three four five", 12);
        assert!(trimmed);
        assert_eq!(cut, "one two…");
        assert!(length(&cut) <= 12);
    }

    #[test]
    fn the_last_entry_of_a_session_log_is_found() {
        let body = "Intro\n\n## 2026-12-10 09:00 UTC\n\nFirst.\n\n## 2026-12-11 10:30 UTC\n\nMapped sync.\n\nNotes: [[Sync]]\n";
        assert_eq!(
            last_entry(body).as_deref(),
            Some("2026-12-11 10:30 UTC: Mapped sync. Notes: [[Sync]]")
        );
        assert_eq!(
            last_entry("## 2026-12-11 10:30 UTC\n\nOnly one.").as_deref(),
            Some("2026-12-11 10:30 UTC: Only one.")
        );
        assert_eq!(last_entry("No entries yet."), None);
    }
}
