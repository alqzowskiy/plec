use plec_core::{
    BuiltinKind, FieldDefinition, FieldKind, Language, SpaceDescription, TypeDefinition,
};

pub const SERVER_NAME: &str = "plec";

pub const SERVER_INSTRUCTIONS: &str = "\
Plec is the user's local research knowledge base: plain Markdown files with YAML frontmatter \
plus JSON Canvas boards. You help with mechanical work (importing, filling fields, linking, \
arranging boards, searching). The user does the thinking.

Object types and their fields:
- paper: title, authors (list), year, venue, url, arxiv_id, abstract, pdf, directions (list of \
direction titles), method, metric, stance (supports | contradicts | neutral | unknown), status \
(to_read | reading | read).
- concept: title, aliases (list), directions (list).
- idea: title, status (raw | developing | tested | dropped), directions (list). Optional \
pipeline_stage (diagnose | gaps | collect | train | measure), only for ideas placed on the \
Pipeline board.
- direction: title. Directions are the research areas everything else is filed under. Say what \
a direction covers in its body; older files may still keep that in a description field.
Every object also has id, tags, created, updated, typed relations (relates_to, supports, \
contradicts, builds_on, part_of) and a free Markdown body. [[Title]] inside a body is a link, \
and backlinks are computed automatically. When two objects share a name, link with the folder: \
[[Concepts/Mode Collapse]].

Boards:
- Pipeline has five sections from left to right: diagnose, gaps, collect, train, measure. \
Pass the stage key or the visible section label as `section`.
- Hypothesis shows the main hypothesis card between a section for supporting material and a \
section for opposing material.
Use add_to_board with `section` and let the server pick a free spot. Give x and y only when \
the user asks for an exact layout.

Spaces:
The app keeps each project in its own space, a separate knowledge base. You work in one space at \
a time and every answer names it in `space`. If an answer carries a `notice` that the app is \
showing a different space, tell the user and ask which one they mean before writing anything. \
Use list_spaces to see the spaces and switch_space to move. Ids and revisions belong to one space.

Rules:
- Do not write or rewrite the body of a concept or an idea unless the user explicitly asks you \
to. Those are the user's own thinking. Importing papers, filling fields, tags, relations and \
board layout are fine.
- update_object needs expected_revision from your latest read of that object. On a \
revision_conflict error, read the object again and retry with current_revision.
- Check for an existing object with search or list_objects before creating a new one. \
import_arxiv never creates duplicates.
- There is no permanent delete. trash_object can be undone with restore_object.
- Lists return at most 100 items. Use offset to page.";

const INTRODUCTION: &str = "\
Plec is the user's local knowledge base: plain Markdown files with YAML frontmatter plus JSON \
Canvas boards. You help with mechanical work (filling fields, linking, arranging boards, \
searching). The user does the thinking.

This space describes its own object types in space.yaml. Each type is a tab in the app with its \
own folder. Call describe_space for every type with its folder, field labels and choices.";

const PAPER_LINE: &str = "\
- paper: title, authors (list), year, venue, url, arxiv_id, abstract, pdf, directions (list of \
direction titles), method, metric, stance (supports | contradicts | neutral | unknown), status \
(to_read | reading | read)";

const CONCEPT_LINE: &str = "- concept: title, aliases (list), directions (list)";

const IDEA_LINE: &str = "\
- idea: title, status (raw | developing | tested | dropped), directions (list). Optional \
pipeline_stage (diagnose | gaps | collect | train | measure), only for ideas placed on the \
Pipeline board";

const DIRECTION_LINE: &str = "\
- direction: title. Directions are the research areas everything else is filed under. Say what \
a direction covers in its body";

const LINKS: &str = "\
Every object also has id, tags, created, updated, typed relations (relates_to, supports, \
contradicts, builds_on, part_of) and a free Markdown body. [[Title]] inside a body is a link, \
and backlinks are computed automatically. When two objects share a name, link with the folder, \
for example [[Notes/Kickoff]].";

const BOARDS: &str = "\
Boards:
Use add_to_board with `section` and let the server pick a free spot. Give x and y only when the \
user asks for an exact layout.";

const SPACES: &str = "\
Spaces:
The app keeps each project in its own space, a separate knowledge base. You work in one space at \
a time and every answer names it in `space`. If an answer carries a `notice` that the app is \
showing a different space, tell the user and ask which one they mean before writing anything. \
Use list_spaces to see the spaces and switch_space to move. Ids and revisions belong to one space. \
If an answer carries `space_problems`, space.yaml has a mistake and the space uses its last valid \
description; tell the user.";

const PROJECT_MEMORY: &str = "\
Project memory:
This space is the memory of a code project, so you do not have to re-read the whole codebase \
every session. Start every session with project_brief instead of reading the code. Then call \
stale_notes: it lists the notes whose source files changed since they were last checked, with \
the changed files. Re-read only those files, update the notes and call mark_verified on each \
note you checked. Before reading code about a topic, call recall with that topic. Keep notes \
small, one per module, decision or term, and give every note `sources`: paths relative to the \
code folder, as files, folders or simple globs such as src/**/*.rs. Before you finish, call \
record_session with a short summary and the notes you touched. When the memory is empty, follow \
the map_project prompt.";

pub fn field_summary(field: &FieldDefinition) -> String {
    let name = field.name.as_str();
    match field.kind {
        FieldKind::Text => name.to_owned(),
        FieldKind::LongText => format!("{name} (long text)"),
        FieldKind::Integer => format!("{name} (integer)"),
        FieldKind::Number => format!("{name} (number)"),
        FieldKind::List => format!("{name} (list)"),
        FieldKind::Choice => format!("{name} ({})", field.choices.join(" | ")),
        FieldKind::Date => format!("{name} (date YYYY-MM-DD)"),
        FieldKind::Checkbox => format!("{name} (true or false)"),
        FieldKind::Url => format!("{name} (url)"),
    }
}

fn type_line(definition: &TypeDefinition) -> String {
    let builtin = match definition.builtin {
        Some(BuiltinKind::Paper) => Some(PAPER_LINE),
        Some(BuiltinKind::Concept) => Some(CONCEPT_LINE),
        Some(BuiltinKind::Idea) => Some(IDEA_LINE),
        Some(BuiltinKind::Direction) => Some(DIRECTION_LINE),
        None => None,
    };
    let added: Vec<String> = definition
        .fields
        .iter()
        .filter(|field| !field.builtin)
        .map(field_summary)
        .collect();
    let mut line = match builtin {
        Some(line) => line.to_owned(),
        None => format!(
            "- {} ({}, folder {}): title",
            definition.id,
            definition.display_name(Language::English),
            definition.folder
        ),
    };
    if !added.is_empty() {
        line.push_str(", ");
        line.push_str(&added.join(", "));
    }
    line.push('.');
    line
}

pub fn instructions_for(space: &SpaceDescription) -> String {
    if space.is_research() {
        return SERVER_INSTRUCTIONS.to_owned();
    }
    let has = |kind: BuiltinKind| space.has_type(&kind.object_type());
    let lines: Vec<String> = space.types.iter().map(type_line).collect();
    let mut rules: Vec<&str> = Vec::new();
    if has(BuiltinKind::Concept) || has(BuiltinKind::Idea) {
        rules.push(
            "- Do not write or rewrite the body of a concept or an idea unless the user \
explicitly asks you to. Those are the user's own thinking.",
        );
    }
    rules.push(
        "- update_object needs expected_revision from your latest read of that object. On a \
revision_conflict error, read the object again and retry with current_revision.",
    );
    rules.push(
        "- Check for an existing object with search or list_objects before creating a new one.",
    );
    if has(BuiltinKind::Paper) {
        rules.push("- import_arxiv never creates duplicate papers.");
    } else {
        rules.push("- This space has no papers, so the import tools are not available.");
    }
    rules.push("- There is no permanent delete. trash_object can be undone with restore_object.");
    rules.push("- Lists return at most 100 items. Use offset to page.");
    let project = if space.project.is_some() {
        format!("\n\n{PROJECT_MEMORY}")
    } else {
        String::new()
    };
    format!(
        "{INTRODUCTION}\n\nObject types and their fields:\n{}\n{LINKS}\n\n{BOARDS}\n\n{SPACES}{project}\n\nRules:\n{}",
        lines.join("\n"),
        rules.join("\n")
    )
}

pub fn fields_description(space: &SpaceDescription) -> Option<String> {
    if space.is_research() {
        return None;
    }
    let parts: Vec<String> = space
        .types
        .iter()
        .map(|definition| {
            let fields: Vec<String> = definition.fields.iter().map(field_summary).collect();
            if fields.is_empty() {
                format!("{}: none", definition.id)
            } else {
                format!("{}: {}", definition.id, fields.join(", "))
            }
        })
        .collect();
    Some(format!(
        "Type-specific fields. {}. Call describe_space for labels and choices.",
        parts.join(". ")
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use plec_core::{SpacePreset, space::research_description};

    #[test]
    fn a_research_space_keeps_the_original_instructions() {
        assert_eq!(
            instructions_for(research_description()),
            SERVER_INSTRUCTIONS
        );
        assert_eq!(fields_description(research_description()), None);
    }

    #[test]
    fn other_spaces_list_their_own_types() {
        let project = SpaceDescription::preset(SpacePreset::Project, Language::English);
        let text = instructions_for(&project);
        assert!(
            text.contains(
                "- task (Tasks, folder Tasks): title, status (todo | doing | done), sources (list)."
            ),
            "{text}"
        );
        assert!(text.contains("describe_space"), "{text}");
        assert!(text.contains("no papers"), "{text}");
        assert!(!text.contains("Pipeline"), "{text}");
        assert!(!text.contains('\u{2014}'));
        let fields = fields_description(&project).expect("fields");
        assert!(
            fields.contains("decision: status (proposed | accepted | superseded)"),
            "{fields}"
        );
    }

    #[test]
    fn only_spaces_with_a_project_section_are_told_about_project_memory() {
        let project = SpaceDescription::preset(SpacePreset::Project, Language::English);
        let text = instructions_for(&project);
        for expected in [
            "Project memory:",
            "project_brief",
            "stale_notes",
            "mark_verified",
            "recall",
            "record_session",
            "map_project",
        ] {
            assert!(text.contains(expected), "{expected}: {text}");
        }
        assert!(
            text.find("project_brief") < text.find("Rules:"),
            "the project section comes before the rules"
        );
        let mut without = project.clone();
        without.project = None;
        assert!(!instructions_for(&without).contains("project_brief"));
        let blank = SpaceDescription::preset(SpacePreset::Blank, Language::English);
        assert!(!instructions_for(&blank).contains("Project memory"));
        assert!(!SERVER_INSTRUCTIONS.contains("project_brief"));
    }
}
