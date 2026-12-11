use std::collections::HashSet;
use std::fs;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use plec_core::arxiv::ArxivSource;
use plec_core::board::{parse_canvas, validate_canvas};
use plec_core::{
    ActivityAction, BoardItemDraft, BoardMove, FieldValue, Language, ListQuery, ObjectDetail,
    ObjectDraft, ObjectPatch, ObjectType, PlecError, PlecResult, RelationType, SortKey, Workspace,
};
use serde_json::Value;
use tempfile::TempDir;

const ARXIV_FIXTURE: &str = include_str!("fixtures/arxiv_1706.03762.xml");

fn open_vault(language: Language) -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open_with_starter_data(directory.path().join("Vault"), language, true)
            .expect("open");
    (directory, workspace)
}

fn read_file(workspace: &Workspace, relative: &str) -> String {
    fs::read_to_string(workspace.absolute_path(relative)).expect("vault file is readable")
}

fn create(workspace: &Workspace, object_type: ObjectType, title: &str, body: &str) -> ObjectDetail {
    let mut draft = ObjectDraft::titled(object_type, title);
    draft.body = body.to_owned();
    workspace.create_object(draft).expect("create")
}

fn body_patch(body: &str) -> ObjectPatch {
    ObjectPatch {
        body: Some(body.to_owned()),
        ..ObjectPatch::default()
    }
}

fn title_patch(title: &str) -> ObjectPatch {
    ObjectPatch {
        title: Some(title.to_owned()),
        ..ObjectPatch::default()
    }
}

fn list_of(workspace: &Workspace, object_type: ObjectType) -> Vec<String> {
    workspace
        .list_objects(&ListQuery {
            object_type: Some(object_type),
            ..ListQuery::default()
        })
        .expect("list")
        .items
        .into_iter()
        .map(|item| item.title)
        .collect()
}

#[test]
fn fresh_vault_gets_english_starter_data() {
    let (_directory, workspace) = open_vault(Language::English);
    let counts = workspace.counts().expect("counts");
    assert_eq!(counts.directions, 7);
    assert_eq!(counts.ideas, 1);
    assert_eq!(counts.papers, 0);
    assert_eq!(counts.concepts, 0);
    assert_eq!(counts.boards, 2);
    assert!(read_file(&workspace, "Ideas/Main hypothesis.md").contains("Targeted collection"));
    assert!(
        workspace
            .absolute_path("Directions/AI Homogenization.md")
            .is_file()
    );
    assert!(workspace.absolute_path("Attachments").is_dir());
    assert!(workspace.absolute_path(".plec/config.json").is_file());
    assert!(workspace.absolute_path(".plec/index.sqlite").is_file());
    let boards: Vec<String> = workspace
        .list_boards()
        .expect("boards")
        .into_iter()
        .map(|board| board.name)
        .collect();
    assert_eq!(boards, vec!["Hypothesis", "Pipeline"]);
}

#[test]
fn fresh_vault_gets_russian_starter_data() {
    let (_directory, workspace) = open_vault(Language::Russian);
    assert!(read_file(&workspace, "Ideas/Главная гипотеза.md").contains("Целенаправленный сбор"));
    let pipeline = workspace.get_board("Pipeline").expect("pipeline");
    let labels: Vec<&str> = pipeline
        .sections
        .iter()
        .filter_map(|section| section.label.as_deref())
        .collect();
    assert_eq!(
        labels,
        vec![
            "Диагностика",
            "Обнаружение пробелов",
            "Сбор данных",
            "Обучение",
            "Измерение"
        ]
    );
    assert_eq!(pipeline.edges.len(), 4);
    let hypothesis = workspace.get_board("Hypothesis").expect("hypothesis");
    let labels: Vec<&str> = hypothesis
        .sections
        .iter()
        .filter_map(|section| section.label.as_deref())
        .collect();
    assert_eq!(labels, vec!["За", "Против"]);
    assert_eq!(hypothesis.items.len(), 1);
    assert_eq!(hypothesis.items[0].kind, "object");
    assert_eq!(
        hypothesis.items[0]
            .object
            .as_ref()
            .map(|object| object.title.as_str()),
        Some("Главная гипотеза")
    );
}

fn assert_follows_json_canvas_specification(text: &str, vault_root: &Path) {
    let document: Value = serde_json::from_str(text).expect("canvas is JSON");
    let nodes = document["nodes"].as_array().expect("nodes array");
    let mut node_ids = HashSet::new();
    for node in nodes {
        let id = node["id"].as_str().expect("node id is a string");
        assert!(node_ids.insert(id.to_owned()), "duplicate node id {id}");
        for key in ["x", "y", "width", "height"] {
            assert!(node[key].is_i64(), "node {id} needs integer {key}");
        }
        match node["type"].as_str().expect("node type") {
            "text" => assert!(node["text"].is_string()),
            "file" => {
                let file = node["file"].as_str().expect("file path");
                assert!(
                    vault_root.join(file).is_file(),
                    "{file} must exist in the vault"
                );
            }
            "link" => assert!(node["url"].is_string()),
            "group" => assert!(node.get("label").is_none_or(Value::is_string)),
            other => panic!("unknown node type {other}"),
        }
        if let Some(color) = node.get("color") {
            let color = color.as_str().expect("color is a string");
            assert!(color.starts_with('#') || ("1"..="6").contains(&color));
        }
    }
    for edge in document["edges"].as_array().expect("edges array") {
        assert!(edge["id"].is_string());
        for endpoint in ["fromNode", "toNode"] {
            let target = edge[endpoint].as_str().expect("edge endpoint");
            assert!(
                node_ids.contains(target),
                "edge points to missing node {target}"
            );
        }
        for side in ["fromSide", "toSide"] {
            if let Some(side) = edge.get(side) {
                assert!(["top", "right", "bottom", "left"].contains(&side.as_str().expect("side")));
            }
        }
        for end in ["fromEnd", "toEnd"] {
            if let Some(end) = edge.get(end) {
                assert!(["none", "arrow"].contains(&end.as_str().expect("end")));
            }
        }
    }
}

#[test]
fn starter_boards_are_valid_json_canvas() {
    for language in [Language::English, Language::Russian] {
        let (_directory, workspace) = open_vault(language);
        for board in workspace.list_boards().expect("boards") {
            let text = read_file(&workspace, &board.path);
            assert_follows_json_canvas_specification(&text, workspace.root());
            let canvas = parse_canvas(&text).expect("parse");
            assert_eq!(validate_canvas(&canvas), Vec::<String>::new());
        }
    }
}

#[test]
fn boards_stay_valid_json_canvas_after_edits() {
    let (_directory, workspace) = open_vault(Language::English);
    let paper = create(&workspace, ObjectType::PAPER, "Edited board paper", "");
    let draft = BoardItemDraft {
        object_id: Some(paper.id.clone()),
        section: Some("Training".into()),
        ..BoardItemDraft::default()
    };
    let (_, card) = workspace.add_to_board("Pipeline", &draft).expect("add");
    let note = BoardItemDraft {
        text: Some("A free note".into()),
        ..BoardItemDraft::default()
    };
    let (_, note) = workspace.add_to_board("Pipeline", &note).expect("add note");
    workspace
        .connect_on_board("Pipeline", &note, &card, Some("explains"))
        .expect("connect");
    let text = read_file(&workspace, "Boards/Pipeline.canvas");
    assert_follows_json_canvas_specification(&text, workspace.root());
    assert!(text.contains("plecObjectId"));
}

#[test]
fn existing_folder_is_indexed_without_seeding_or_rewriting() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Existing");
    fs::create_dir_all(root.join("Papers")).expect("mkdir");
    let original = "A note written in another editor about [[Entropy]].\n";
    fs::write(root.join("Papers/Mine.md"), original).expect("write");

    let workspace = Workspace::open(&root, Language::English).expect("open");
    let counts = workspace.counts().expect("counts");
    assert_eq!(counts.papers, 1);
    assert_eq!(counts.directions, 0);
    assert_eq!(counts.boards, 0);
    assert_eq!(read_file(&workspace, "Papers/Mine.md"), original);

    let listed = workspace
        .list_objects(&ListQuery::default())
        .expect("list")
        .items;
    assert_eq!(listed[0].title, "Mine");
    let detail = workspace.get_object(&listed[0].id).expect("get");
    assert_eq!(detail.body, original);
    assert_eq!(detail.fields["status"], FieldValue::Text("to_read".into()));
    assert_eq!(detail.links[0].target, "Entropy");
    assert_eq!(read_file(&workspace, "Papers/Mine.md"), original);

    let concept = create(&workspace, ObjectType::CONCEPT, "Entropy", "");
    workspace
        .link_objects(&concept.id, &detail.id, RelationType::RelatesTo)
        .expect("link");
    let adopted = read_file(&workspace, "Papers/Mine.md");
    assert!(adopted.starts_with("---\n"));
    assert!(adopted.contains(&format!("id: {}", detail.id)));
    assert!(adopted.ends_with(original));
    assert_eq!(workspace.get_object(&detail.id).expect("get").title, "Mine");
}

#[test]
fn a_new_space_can_start_without_starter_data() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Side project");
    let workspace =
        Workspace::open_with_starter_data(&root, Language::English, false).expect("open");
    let counts = workspace.counts().expect("counts");
    assert_eq!(
        (
            counts.papers,
            counts.concepts,
            counts.ideas,
            counts.directions,
            counts.boards
        ),
        (0, 0, 0, 0, 0)
    );
    for folder in [
        "Papers",
        "Concepts",
        "Ideas",
        "Directions",
        "Boards",
        "Attachments",
    ] {
        assert!(root.join(folder).is_dir(), "{folder}");
    }
    drop(workspace);
    let reopened = Workspace::open(&root, Language::English).expect("reopen");
    assert_eq!(reopened.counts().expect("counts").directions, 0);
    assert!(reopened.graph(0).expect("graph").nodes.is_empty());
}

#[test]
fn an_object_can_be_created_under_an_id_chosen_beforehand() {
    let (_directory, workspace) = open_vault(Language::English);
    let id = "5f0c2b1e-8d4a-4c55-9a1e-2b7c3d4e5f60";
    let created = workspace
        .create_object_with_id(id, ObjectDraft::titled(ObjectType::CONCEPT, "Entropy"))
        .expect("create");
    assert_eq!(created.id, id);
    assert!(read_file(&workspace, &created.path).contains(id));
    assert_eq!(workspace.get_object(id).expect("get").title, "Entropy");

    let taken = workspace.create_object_with_id(id, ObjectDraft::titled(ObjectType::IDEA, "Other"));
    assert!(matches!(taken, Err(PlecError::InvalidArgument(_))));
    let malformed = workspace
        .create_object_with_id("not an id", ObjectDraft::titled(ObjectType::IDEA, "Other"));
    assert!(matches!(malformed, Err(PlecError::InvalidArgument(_))));
    assert_eq!(list_of(&workspace, ObjectType::CONCEPT), vec!["Entropy"]);
    assert!(
        list_of(&workspace, ObjectType::IDEA)
            .iter()
            .all(|title| title != "Other")
    );
}

#[test]
fn objects_are_created_read_and_updated_with_revisions() {
    let (_directory, workspace) = open_vault(Language::English);
    let mut draft = ObjectDraft::titled(ObjectType::PAPER, "  Mode collapse:   a survey ");
    draft.fields.insert(
        "authors".into(),
        FieldValue::List(vec!["Ada Lovelace".into()]),
    );
    draft
        .fields
        .insert("year".into(), FieldValue::Integer(2024));
    draft.tags = vec!["#diversity".into(), "survey".into()];
    draft.body = "Notes.".into();
    let created = workspace.create_object(draft).expect("create");

    assert_eq!(created.title, "Mode collapse: a survey");
    assert_eq!(created.path, "Papers/Mode collapse a survey.md");
    assert_eq!(created.tags, vec!["diversity", "survey"]);
    assert_eq!(created.fields["stance"], FieldValue::Text("unknown".into()));
    assert_eq!(created.revision.len(), 64);
    let on_disk = read_file(&workspace, &created.path);
    assert!(on_disk.contains("title: 'Mode collapse: a survey'"));
    assert!(on_disk.contains(&format!("id: {}", created.id)));

    let mut patch = body_patch("Better notes.");
    patch
        .fields
        .insert("stance".into(), Some(FieldValue::Text("supports".into())));
    patch.fields.insert("year".into(), None);
    let updated = workspace
        .update_object(&created.id, patch, &created.revision)
        .expect("update");
    assert_ne!(updated.revision, created.revision);
    assert_eq!(updated.body, "Better notes.\n");
    assert_eq!(
        updated.fields["stance"],
        FieldValue::Text("supports".into())
    );
    assert!(!updated.fields.contains_key("year"));
    assert_eq!(updated.created, created.created);

    let conflict = workspace.update_object(&created.id, body_patch("Stale."), &created.revision);
    assert_eq!(
        conflict,
        Err(PlecError::RevisionConflict {
            current_revision: updated.revision.clone()
        })
    );
    let unchanged = workspace.get_object(&created.id).expect("get");
    assert_eq!(unchanged.body, "Better notes.\n");
    assert_eq!(unchanged.revision, updated.revision);
}

#[test]
fn invalid_input_is_rejected_with_clear_errors() {
    let (_directory, workspace) = open_vault(Language::English);
    let empty_title = workspace.create_object(ObjectDraft::titled(ObjectType::IDEA, "   "));
    assert!(matches!(empty_title, Err(PlecError::InvalidArgument(_))));

    let mut wrong_field = ObjectDraft::titled(ObjectType::CONCEPT, "Entropy");
    wrong_field
        .fields
        .insert("year".into(), FieldValue::Integer(1948));
    assert!(matches!(
        workspace.create_object(wrong_field),
        Err(PlecError::InvalidArgument(_))
    ));

    let idea = create(&workspace, ObjectType::IDEA, "An idea", "");
    let mut bad_choice = ObjectPatch::default();
    bad_choice
        .fields
        .insert("status".into(), Some(FieldValue::Text("finished".into())));
    let error = workspace
        .update_object(&idea.id, bad_choice, &idea.revision)
        .expect_err("invalid status");
    assert_eq!(error.code(), "invalid_argument");
    assert!(
        error
            .to_string()
            .contains("raw, developing, tested, dropped")
    );

    let missing = workspace.get_object("no-such-id").expect_err("missing");
    assert_eq!(missing.code(), "not_found");
}

#[test]
fn wikilinks_become_backlinks() {
    let (_directory, workspace) = open_vault(Language::English);
    let mut entropy = ObjectDraft::titled(ObjectType::CONCEPT, "Entropy");
    entropy.fields.insert(
        "aliases".into(),
        FieldValue::List(vec!["Shannon entropy".into()]),
    );
    let entropy = workspace.create_object(entropy).expect("create");
    let paper = create(
        &workspace,
        ObjectType::PAPER,
        "Measuring diversity",
        "Uses [[Entropy]] and also [[shannon entropy|H]], see [[Main hypothesis]] and [[Not written yet]].",
    );

    let targets: Vec<(String, Option<String>)> = paper
        .links
        .iter()
        .map(|link| {
            (
                link.target.clone(),
                link.resolved
                    .as_ref()
                    .map(|resolved| resolved.title.clone()),
            )
        })
        .collect();
    assert_eq!(
        targets,
        vec![
            ("Entropy".to_owned(), Some("Entropy".to_owned())),
            ("shannon entropy".to_owned(), Some("Entropy".to_owned())),
            (
                "Main hypothesis".to_owned(),
                Some("Main hypothesis".to_owned())
            ),
            ("Not written yet".to_owned(), None),
        ]
    );

    let backlinks = workspace.get_object(&entropy.id).expect("get").backlinks;
    assert_eq!(backlinks.len(), 1);
    assert_eq!(backlinks[0].id, paper.id);
    assert_eq!(backlinks[0].kind, "link");

    let cleared = workspace
        .update_object(&paper.id, body_patch("No links now."), &paper.revision)
        .expect("update");
    assert!(cleared.links.is_empty());
    assert!(
        workspace
            .get_object(&entropy.id)
            .expect("get")
            .backlinks
            .is_empty()
    );
}

#[test]
fn renaming_keeps_links_and_boards_working() {
    let (_directory, workspace) = open_vault(Language::English);
    let concept = create(
        &workspace,
        ObjectType::CONCEPT,
        "Posterior Collapse",
        "Self link [[Posterior Collapse]].",
    );
    let paper = create(
        &workspace,
        ObjectType::PAPER,
        "A paper",
        "About [[posterior collapse#Causes|collapse]] and [[Entropy]].",
    );
    let draft = BoardItemDraft {
        object_id: Some(concept.id.clone()),
        section: Some("diagnose".into()),
        ..BoardItemDraft::default()
    };
    workspace.add_to_board("Pipeline", &draft).expect("add");
    let concept = workspace.get_object(&concept.id).expect("get");

    let renamed = workspace
        .update_object(
            &concept.id,
            title_patch("Diversity Collapse"),
            &concept.revision,
        )
        .expect("rename");
    assert_eq!(renamed.id, concept.id);
    assert_eq!(renamed.path, "Concepts/Diversity Collapse.md");
    assert!(
        !workspace
            .absolute_path("Concepts/Posterior Collapse.md")
            .exists()
    );
    assert_eq!(renamed.body, "Self link [[Diversity Collapse]].\n");

    let paper = workspace.get_object(&paper.id).expect("get");
    assert_eq!(
        paper.body,
        "About [[Diversity Collapse#Causes|collapse]] and [[Entropy]].\n"
    );
    assert_eq!(
        paper.links[0]
            .resolved
            .as_ref()
            .map(|resolved| resolved.id.clone()),
        Some(concept.id.clone())
    );
    assert_eq!(renamed.backlinks.len(), 1);

    let board = workspace.get_board("Pipeline").expect("board");
    assert_eq!(board.items.len(), 1);
    assert!(!board.items[0].missing);
    assert_eq!(
        board.items[0]
            .object
            .as_ref()
            .map(|object| object.title.as_str()),
        Some("Diversity Collapse")
    );
    assert!(
        read_file(&workspace, "Boards/Pipeline.canvas").contains("Concepts/Diversity Collapse.md")
    );
    assert_eq!(renamed.boards[0].name, "Pipeline");
}

#[test]
fn objects_sharing_a_name_are_told_apart_by_folder() {
    let (_directory, workspace) = open_vault(Language::English);
    let concept = create(&workspace, ObjectType::CONCEPT, "Mode Collapse", "");
    assert_eq!(concept.path, "Concepts/Mode Collapse.md");
    let suggestions = workspace.suggest("mode coll", 10).expect("suggest");
    let targets: Vec<&str> = suggestions
        .iter()
        .map(|suggestion| suggestion.link_target.as_str())
        .collect();
    assert!(targets.contains(&"Concepts/Mode Collapse"));
    assert!(targets.contains(&"Directions/Mode Collapse"));

    let paper = create(
        &workspace,
        ObjectType::PAPER,
        "Ambiguity",
        "Concept [[Concepts/Mode Collapse|the concept]], direction [[Directions/Mode Collapse]].",
    );
    let resolved: Vec<ObjectType> = paper
        .links
        .iter()
        .filter_map(|link| {
            link.resolved
                .as_ref()
                .map(|found| found.object_type.clone())
        })
        .collect();
    assert_eq!(resolved, vec![ObjectType::CONCEPT, ObjectType::DIRECTION]);
    assert_eq!(
        workspace
            .get_object(&concept.id)
            .expect("get")
            .backlinks
            .len(),
        1
    );

    workspace
        .update_object(
            &concept.id,
            title_patch("Generalization"),
            &concept.revision,
        )
        .expect("rename onto another shared name");
    let paper = workspace.get_object(&paper.id).expect("get");
    assert_eq!(
        paper.body,
        "Concept [[Concepts/Generalization|the concept]], direction [[Directions/Mode Collapse]].\n"
    );
    assert_eq!(
        paper.links[0]
            .resolved
            .as_ref()
            .map(|found| found.id.clone()),
        Some(concept.id)
    );
}

#[test]
fn renaming_a_direction_updates_its_members() {
    let (_directory, workspace) = open_vault(Language::English);
    let mut draft = ObjectDraft::titled(ObjectType::PAPER, "Member paper");
    draft.fields.insert(
        "directions".into(),
        FieldValue::List(vec!["Mode Collapse".into(), "Generalization".into()]),
    );
    let paper = workspace.create_object(draft).expect("create");
    let directions = workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::DIRECTION),
            ..ListQuery::default()
        })
        .expect("list");
    let direction = directions
        .items
        .iter()
        .find(|item| item.title == "Mode Collapse")
        .expect("seeded direction");
    let members = workspace.get_object(&direction.id).expect("get").backlinks;
    assert_eq!(members[0].id, paper.id);
    assert_eq!(members[0].kind, "direction");

    workspace
        .update_object(
            &direction.id,
            title_patch("Diversity Loss"),
            &direction.revision,
        )
        .expect("rename");
    let paper = workspace.get_object(&paper.id).expect("get");
    assert_eq!(
        paper.fields["directions"],
        FieldValue::List(vec!["Diversity Loss".into(), "Generalization".into()])
    );
    let filtered = workspace
        .list_objects(&ListQuery {
            direction: Some("diversity loss".into()),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(filtered.total, 1);
}

#[test]
fn ideas_are_filed_under_directions_like_papers() {
    let (_directory, workspace) = open_vault(Language::English);
    let mut draft = ObjectDraft::titled(ObjectType::IDEA, "Reward rare strategies");
    draft.fields.insert(
        "directions".into(),
        FieldValue::List(vec!["Mode Collapse".into()]),
    );
    let idea = workspace.create_object(draft).expect("create");
    assert_eq!(
        idea.fields["directions"],
        FieldValue::List(vec!["Mode Collapse".into()])
    );
    let file = read_file(&workspace, &idea.path);
    let status_at = file.find("status: raw").expect("status");
    let directions_at = file
        .find("directions:\n- Mode Collapse\n")
        .expect("directions");
    assert!(status_at < directions_at);

    let direction = workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::DIRECTION),
            ..ListQuery::default()
        })
        .expect("list")
        .items
        .into_iter()
        .find(|item| item.title == "Mode Collapse")
        .expect("seeded direction");
    let members = workspace.get_object(&direction.id).expect("get").backlinks;
    assert!(
        members
            .iter()
            .any(|member| member.id == idea.id && member.kind == "direction")
    );

    workspace
        .update_object(
            &direction.id,
            title_patch("Diversity Loss"),
            &direction.revision,
        )
        .expect("rename");
    let idea = workspace.get_object(&idea.id).expect("get");
    assert_eq!(
        idea.fields["directions"],
        FieldValue::List(vec!["Diversity Loss".into()])
    );
    let filed = workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::IDEA),
            direction: Some("diversity loss".into()),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(filed.total, 1);
}

#[test]
fn an_idea_file_from_another_editor_keeps_its_directions() {
    let (_directory, workspace) = open_vault(Language::English);
    let path = workspace.absolute_path("Ideas/Outside idea.md");
    fs::write(
        &path,
        "---\ntype: idea\ntitle: Outside idea\ndirections: Mode Collapse\n---\nWritten elsewhere.\n",
    )
    .expect("write");
    workspace.refresh().expect("refresh");
    let found = workspace
        .object_summary_at("Ideas/Outside idea.md")
        .expect("summary")
        .expect("indexed");
    assert_eq!(
        found.fields["directions"],
        FieldValue::List(vec!["Mode Collapse".into()])
    );
}

#[test]
fn duplicate_titles_get_distinct_files() {
    let (_directory, workspace) = open_vault(Language::English);
    let first = create(&workspace, ObjectType::IDEA, "Same title", "");
    let second = create(&workspace, ObjectType::IDEA, "same TITLE", "");
    assert_eq!(first.path, "Ideas/Same title.md");
    assert_eq!(second.path, "Ideas/same TITLE 2.md");
    assert_ne!(first.id, second.id);
}

#[test]
fn copied_file_gets_its_own_identity() {
    let (_directory, workspace) = open_vault(Language::English);
    let original = create(&workspace, ObjectType::CONCEPT, "Original", "Text");
    fs::copy(
        workspace.absolute_path("Concepts/Original.md"),
        workspace.absolute_path("Concepts/Original copy.md"),
    )
    .expect("copy");
    workspace.refresh().expect("refresh");
    let concepts = workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::CONCEPT),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(concepts.total, 2);
    let copy = concepts
        .items
        .iter()
        .find(|item| item.path == "Concepts/Original copy.md")
        .expect("copy is listed");
    assert_ne!(copy.id, original.id);
    assert_eq!(
        workspace.get_object(&original.id).expect("get").path,
        "Concepts/Original.md"
    );
    assert_eq!(workspace.get_object(&copy.id).expect("get").id, copy.id);
}

#[test]
fn trash_keeps_objects_restorable() {
    let (_directory, workspace) = open_vault(Language::English);
    let idea = create(&workspace, ObjectType::IDEA, "Disposable", "Body");
    let entry = workspace.trash_object(&idea.id).expect("trash");
    assert_eq!(entry.trash_path, "Ideas/Disposable.md");
    assert_eq!(entry.id.as_deref(), Some(idea.id.as_str()));
    assert!(
        workspace
            .absolute_path(".plec/trash/Ideas/Disposable.md")
            .is_file()
    );
    assert!(!workspace.absolute_path("Ideas/Disposable.md").exists());
    assert_eq!(
        workspace.get_object(&idea.id).expect_err("gone").code(),
        "not_found"
    );
    assert!(
        workspace
            .search("Disposable", &[], 10)
            .expect("search")
            .is_empty()
    );
    assert_eq!(
        workspace.list_trash().expect("trash")[0].title,
        "Disposable"
    );

    let restored = workspace.restore_object(&idea.id).expect("restore");
    assert_eq!(restored.id, idea.id);
    assert_eq!(restored.path, "Ideas/Disposable.md");
    assert_eq!(restored.body, "Body\n");
    assert!(workspace.list_trash().expect("trash").is_empty());

    workspace.trash_object(&idea.id).expect("trash again");
    assert_eq!(
        workspace
            .delete_trash_entry("../../Ideas/Main hypothesis.md")
            .expect_err("unsafe")
            .code(),
        "invalid_argument"
    );
    workspace
        .delete_trash_entry("Ideas/Disposable.md")
        .expect("delete");
    assert!(workspace.list_trash().expect("trash").is_empty());
    assert_eq!(
        workspace.restore_object(&idea.id).expect_err("gone").code(),
        "not_found"
    );
}

#[test]
fn boards_can_be_trashed_and_restored() {
    let (_directory, workspace) = open_vault(Language::English);
    let entry = workspace.trash_board("Hypothesis").expect("trash");
    assert_eq!(entry.kind, "board");
    assert_eq!(workspace.counts().expect("counts").boards, 1);
    let restored = workspace
        .restore_trash_entry(&entry.trash_path)
        .expect("restore");
    assert_eq!(restored, "Boards/Hypothesis.canvas");
    assert_eq!(
        workspace
            .get_board("hypothesis")
            .expect("board")
            .items
            .len(),
        1
    );
    workspace.trash_board("Hypothesis").expect("trash");
    assert_eq!(workspace.empty_trash().expect("empty"), 1);
}

#[test]
fn typed_relations_are_stored_and_reported_both_ways() {
    let (_directory, workspace) = open_vault(Language::English);
    let paper = create(&workspace, ObjectType::PAPER, "Evidence", "");
    let idea = create(&workspace, ObjectType::IDEA, "Claim", "");
    let linked = workspace
        .link_objects(&paper.id, &idea.id, RelationType::Supports)
        .expect("link");
    assert_eq!(linked.relations.len(), 1);
    assert_eq!(
        linked.relations[0]
            .target
            .as_ref()
            .map(|t| t.title.as_str()),
        Some("Claim")
    );
    let again = workspace
        .link_objects(&paper.id, &idea.id, RelationType::Supports)
        .expect("link twice");
    assert_eq!(again.relations.len(), 1);
    assert_eq!(again.revision, linked.revision);
    assert!(read_file(&workspace, &paper.path).contains(&format!("target_id: {}", idea.id)));

    let backlinks = workspace.get_object(&idea.id).expect("get").backlinks;
    assert_eq!(backlinks[0].kind, "supports");

    assert_eq!(
        workspace
            .link_objects(&paper.id, &paper.id, RelationType::RelatesTo)
            .expect_err("self")
            .code(),
        "invalid_argument"
    );
    assert_eq!(
        workspace
            .link_objects(&paper.id, "ghost", RelationType::RelatesTo)
            .expect_err("ghost")
            .code(),
        "not_found"
    );
    assert_eq!(
        workspace
            .unlink_objects(&paper.id, &idea.id, Some(RelationType::Contradicts))
            .expect_err("other type")
            .code(),
        "not_found"
    );
    let unlinked = workspace
        .unlink_objects(&paper.id, &idea.id, None)
        .expect("unlink");
    assert!(unlinked.relations.is_empty());
    assert!(
        workspace
            .get_object(&idea.id)
            .expect("get")
            .backlinks
            .is_empty()
    );
}

#[test]
fn board_items_are_placed_connected_moved_and_removed() {
    let (_directory, workspace) = open_vault(Language::English);
    let papers: Vec<ObjectDetail> = (1..=5)
        .map(|number| {
            create(
                &workspace,
                ObjectType::PAPER,
                &format!("Paper {number}"),
                "",
            )
        })
        .collect();
    let mut cards = Vec::new();
    for paper in &papers {
        let draft = BoardItemDraft {
            object_id: Some(paper.id.clone()),
            section: Some("Диагностика".into()),
            ..BoardItemDraft::default()
        };
        let (_, card) = workspace.add_to_board("Pipeline", &draft).expect("add");
        cards.push(card);
    }
    let board = workspace
        .get_board("Boards/Pipeline.canvas")
        .expect("board");
    let diagnosis = board
        .sections
        .iter()
        .find(|section| section.stage.as_deref() == Some("diagnose"))
        .expect("section");
    assert_eq!(diagnosis.label.as_deref(), Some("Diagnosis"));
    assert_eq!(board.items.len(), 5);
    assert!(
        board
            .items
            .iter()
            .all(|item| item.section.as_deref() == Some(diagnosis.id.as_str()))
    );
    for (position, first) in board.items.iter().enumerate() {
        for second in &board.items[position + 1..] {
            let apart = first.x + first.width <= second.x
                || second.x + second.width <= first.x
                || first.y + first.height <= second.y
                || second.y + second.height <= first.y;
            assert!(apart, "cards must not overlap");
        }
    }

    let repeated = BoardItemDraft {
        object_id: Some(papers[0].id.clone()),
        ..BoardItemDraft::default()
    };
    let (unchanged, same_card) = workspace.add_to_board("Pipeline", &repeated).expect("add");
    assert_eq!(same_card, cards[0]);
    assert_eq!(unchanged.items.len(), 5);

    let (connected, edge) = workspace
        .connect_on_board("Pipeline", &papers[0].id, &cards[1], Some("extends"))
        .expect("connect");
    assert_eq!(connected.edges.len(), 5);
    let arrow = connected
        .edges
        .iter()
        .find(|found| found.id == edge)
        .expect("edge");
    assert_eq!(arrow.from, cards[0]);
    assert_eq!(arrow.label.as_deref(), Some("extends"));

    let before = connected
        .items
        .iter()
        .find(|item| item.id == cards[0])
        .expect("card")
        .clone();
    let moves = [BoardMove {
        id: diagnosis.id.clone(),
        x: Some(diagnosis.x - 1000),
        ..BoardMove::default()
    }];
    let moved = workspace
        .move_board_items("Pipeline", &moves)
        .expect("move");
    let after = moved
        .items
        .iter()
        .find(|item| item.id == cards[0])
        .expect("card");
    assert_eq!(after.x, before.x - 1000);
    assert_eq!(after.y, before.y);

    let (trimmed, removed) = workspace
        .remove_from_board("Pipeline", std::slice::from_ref(&cards[0]))
        .expect("remove");
    assert_eq!(removed, 1);
    assert_eq!(trimmed.items.len(), 4);
    assert_eq!(trimmed.edges.len(), 4);
    assert_eq!(
        workspace
            .get_object(&papers[0].id)
            .expect("object stays")
            .title,
        "Paper 1"
    );

    let missing_section = BoardItemDraft {
        text: Some("note".into()),
        section: Some("Nowhere".into()),
        ..BoardItemDraft::default()
    };
    let error = workspace
        .add_to_board("Pipeline", &missing_section)
        .expect_err("no section");
    assert_eq!(error.code(), "not_found");
    assert!(error.to_string().contains("Diagnosis"));
    assert_eq!(
        workspace.get_board("Nope").expect_err("no board").code(),
        "not_found"
    );
}

#[test]
fn new_boards_get_sections_and_unique_names() {
    let (_directory, workspace) = open_vault(Language::English);
    let board = workspace
        .create_board("Reading plan", &["Now".to_owned(), "Later".to_owned()])
        .expect("create");
    assert_eq!(board.path, "Boards/Reading plan.canvas");
    assert_eq!(board.sections.len(), 2);
    assert!(board.sections[0].x + board.sections[0].width < board.sections[1].x);
    assert_eq!(
        workspace
            .create_board("reading PLAN", &[])
            .expect_err("duplicate")
            .code(),
        "invalid_argument"
    );
    let renamed = workspace
        .rename_board("Reading plan", "Reading queue")
        .expect("rename");
    assert_eq!(renamed.path, "Boards/Reading queue.canvas");
    assert_eq!(workspace.list_boards().expect("boards").len(), 3);
}

#[test]
fn lists_filter_sort_and_search() {
    let (_directory, workspace) = open_vault(Language::English);
    for (title, year, stance) in [
        ("Beta", 2021, "supports"),
        ("Alpha", 2023, "contradicts"),
        ("Gamma", 2019, "supports"),
    ] {
        let mut draft = ObjectDraft::titled(ObjectType::PAPER, title);
        draft
            .fields
            .insert("year".into(), FieldValue::Integer(year));
        draft
            .fields
            .insert("stance".into(), FieldValue::Text(stance.into()));
        draft.tags = vec!["batch".into()];
        draft.body = format!("Unique marker {title}xyz");
        workspace.create_object(draft).expect("create");
    }
    assert_eq!(
        list_of(&workspace, ObjectType::PAPER),
        vec!["Alpha", "Beta", "Gamma"]
    );
    let newest_first = workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::PAPER),
            sort: SortKey::Year,
            descending: true,
            limit: 2,
            offset: 1,
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(newest_first.total, 3);
    let titles: Vec<&str> = newest_first
        .items
        .iter()
        .map(|item| item.title.as_str())
        .collect();
    assert_eq!(titles, vec!["Beta", "Gamma"]);
    let supporting = workspace
        .list_objects(&ListQuery {
            stance: Some("supports".into()),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(supporting.total, 2);
    assert_eq!(workspace.list_tags().expect("tags")[0].count, 3);
    let hits = workspace.search("gammaxyz", &[], 5).expect("search");
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].title, "Gamma");
    assert_eq!(
        workspace.suggest("alp", 5).expect("suggest")[0].title,
        "Alpha"
    );
}

#[test]
fn index_is_rebuilt_from_files() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    let (paper_id, concept_id) = {
        let workspace =
            Workspace::open_with_starter_data(&root, Language::English, true).expect("open");
        let concept = create(&workspace, ObjectType::CONCEPT, "Entropy", "");
        let paper = create(&workspace, ObjectType::PAPER, "Reader", "See [[Entropy]].");
        (paper.id, concept.id)
    };
    for suffix in ["", "-wal", "-shm"] {
        let _ = fs::remove_file(root.join(format!(".plec/index.sqlite{suffix}")));
    }
    let workspace = Workspace::open(&root, Language::English).expect("reopen");
    let counts = workspace.counts().expect("counts");
    assert_eq!(
        (
            counts.papers,
            counts.concepts,
            counts.directions,
            counts.boards
        ),
        (1, 1, 7, 2)
    );
    assert_eq!(
        workspace.get_object(&concept_id).expect("get").backlinks[0].id,
        paper_id
    );
    assert_eq!(
        workspace.search("reader", &[], 5).expect("search")[0].id,
        paper_id
    );

    fs::write(root.join(".plec/index.sqlite"), b"this is not a database").expect("corrupt");
    drop(workspace);
    let workspace = Workspace::open(&root, Language::English).expect("reopen after corruption");
    assert_eq!(workspace.counts().expect("counts").directions, 7);
    let rebuilt = workspace.rebuild_index().expect("rebuild");
    assert_eq!(rebuilt, workspace.counts().expect("counts"));
    assert_eq!(rebuilt.papers, 1);
}

#[test]
fn a_space_from_before_the_rename_keeps_its_index_trash_and_history() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    let (kept_id, trashed_id) = {
        let workspace = Workspace::open(&root, Language::English).expect("open");
        workspace.set_actor("Claude Desktop", "session-1");
        let kept = create(&workspace, ObjectType::IDEA, "Kept", "Body");
        let trashed = create(&workspace, ObjectType::IDEA, "Disposable", "Body");
        workspace.trash_object(&trashed.id).expect("trash");
        (kept.id, trashed.id)
    };
    let config = "{\n  \"version\": 1,\n  \"written_by\": \"an older version\"\n}\n";
    fs::write(root.join(".plec/config.json"), config).expect("config");
    for entry in fs::read_dir(root.join(".plec/activity/changes")).expect("changes") {
        let path = entry.expect("entry").path();
        let text = fs::read_to_string(&path).expect("read");
        fs::write(&path, text.replace("\".plec/", "\".plura/")).expect("write");
    }
    fs::rename(root.join(".plec"), root.join(".plura")).expect("make it look older");

    let workspace = Workspace::open(&root, Language::English).expect("reopen");
    assert!(!root.join(".plura").exists());
    assert_eq!(read_file(&workspace, ".plec/config.json"), config);
    assert!(workspace.absolute_path(".plec/index.sqlite").is_file());
    assert_eq!(workspace.get_object(&kept_id).expect("get").title, "Kept");
    let trash = workspace.list_trash().expect("trash");
    assert_eq!(trash.len(), 1);
    assert_eq!(trash[0].title, "Disposable");

    let history = workspace.list_activity(50).expect("history");
    assert_eq!(history.len(), 3);
    let trashing = history
        .iter()
        .find(|entry| entry.action == ActivityAction::Trashed)
        .expect("trashing was recorded");
    workspace.undo_activity(&trashing.id).expect("undo");
    assert!(workspace.list_trash().expect("trash").is_empty());
    assert!(!root.join(".plura").exists());
    assert_eq!(
        workspace.get_object(&trashed_id).expect("restored").path,
        "Ideas/Disposable.md"
    );
}

#[test]
fn a_space_with_both_internal_folders_keeps_the_current_one() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    drop(Workspace::open_with_starter_data(&root, Language::English, true).expect("open"));
    fs::create_dir_all(root.join(".plura")).expect("stray folder");
    fs::write(root.join(".plura/config.json"), "stale").expect("stray config");
    let workspace = Workspace::open(&root, Language::English).expect("reopen");
    assert_eq!(workspace.counts().expect("counts").directions, 7);
    assert_ne!(read_file(&workspace, ".plec/config.json"), "stale");
    assert!(root.join(".plura/config.json").is_file());
}

struct FixtureSource {
    metadata_requests: AtomicUsize,
    pdf_requests: AtomicUsize,
}

impl FixtureSource {
    fn new() -> Self {
        Self {
            metadata_requests: AtomicUsize::new(0),
            pdf_requests: AtomicUsize::new(0),
        }
    }
}

impl ArxivSource for FixtureSource {
    fn metadata_xml(&self, arxiv_id: &str) -> PlecResult<String> {
        assert_eq!(arxiv_id, "1706.03762");
        self.metadata_requests.fetch_add(1, Ordering::SeqCst);
        Ok(ARXIV_FIXTURE.to_owned())
    }

    fn pdf(&self, _arxiv_id: &str) -> PlecResult<Vec<u8>> {
        self.pdf_requests.fetch_add(1, Ordering::SeqCst);
        Ok(b"%PDF-1.7 fixture".to_vec())
    }
}

#[test]
fn arxiv_import_creates_a_paper_once() {
    let (_directory, workspace) = open_vault(Language::English);
    let source = FixtureSource::new();
    let first = workspace
        .import_arxiv(&source, "https://arxiv.org/abs/1706.03762v7")
        .expect("import");
    assert!(first.created);
    let paper = &first.object;
    assert_eq!(paper.title, "Attention Is All You Need");
    assert_eq!(paper.path, "Papers/Attention Is All You Need.md");
    assert_eq!(
        paper.fields["arxiv_id"],
        FieldValue::Text("1706.03762".into())
    );
    assert_eq!(paper.fields["year"], FieldValue::Integer(2017));
    assert_eq!(
        paper.fields["url"],
        FieldValue::Text("https://arxiv.org/abs/1706.03762".into())
    );
    assert_eq!(paper.fields["status"], FieldValue::Text("to_read".into()));
    let authors = paper.fields["authors"].as_list().expect("authors");
    assert_eq!(authors.len(), 8);
    assert_eq!(authors[0], "Ashish Vaswani");
    assert!(
        paper.fields["abstract"]
            .as_text()
            .expect("abstract")
            .starts_with("The dominant sequence transduction models")
    );

    for reference in [
        "1706.03762",
        "arxiv.org/pdf/1706.03762v2.pdf",
        "arXiv:1706.03762",
    ] {
        let repeated = workspace
            .import_arxiv(&source, reference)
            .expect("import again");
        assert!(!repeated.created);
        assert_eq!(repeated.object.id, paper.id);
    }
    assert_eq!(source.metadata_requests.load(Ordering::SeqCst), 1);
    assert_eq!(workspace.counts().expect("counts").papers, 1);
    assert_eq!(
        workspace
            .import_arxiv(&source, "not an id")
            .expect_err("invalid")
            .code(),
        "invalid_argument"
    );

    let with_pdf = workspace.download_pdf(&source, &paper.id).expect("pdf");
    assert_eq!(
        with_pdf.fields["pdf"],
        FieldValue::Text("Attachments/1706.03762.pdf".into())
    );
    assert!(
        workspace
            .absolute_path("Attachments/1706.03762.pdf")
            .is_file()
    );
    workspace
        .download_pdf(&source, &paper.id)
        .expect("pdf again");
    assert_eq!(source.pdf_requests.load(Ordering::SeqCst), 1);
}

#[test]
fn vault_files_are_plain_markdown_for_other_editors() {
    let (_directory, workspace) = open_vault(Language::English);
    let paper = create(
        &workspace,
        ObjectType::PAPER,
        "Readable elsewhere",
        "# Heading\n\nLink to [[Main hypothesis]] and math $x^2$.\n",
    );
    let text = read_file(&workspace, &paper.path);
    let mut sections = text.splitn(3, "---\n");
    assert_eq!(sections.next(), Some(""));
    let frontmatter: serde_json::Map<String, Value> =
        serde_yaml::from_str(sections.next().expect("frontmatter")).expect("yaml");
    assert_eq!(frontmatter["type"], "paper");
    assert_eq!(frontmatter["title"], "Readable elsewhere");
    assert_eq!(
        sections.next(),
        Some("\n# Heading\n\nLink to [[Main hypothesis]] and math $x^2$.\n")
    );
    let visible_root_entries: Vec<String> = fs::read_dir(workspace.root())
        .expect("read_dir")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| !name.starts_with('.'))
        .collect();
    let mut sorted = visible_root_entries;
    sorted.sort();
    assert_eq!(
        sorted,
        vec![
            "Attachments",
            "Boards",
            "Concepts",
            "Directions",
            "Ideas",
            "Papers"
        ]
    );
}

#[test]
fn opening_a_folder_never_adds_example_notes() {
    let directory = tempfile::tempdir().expect("tempdir");
    let empty = directory.path().join("Empty");
    let hidden_only = directory.path().join("Hidden only");
    fs::create_dir_all(&empty).expect("mkdir");
    fs::create_dir_all(hidden_only.join(".git")).expect("mkdir");
    fs::write(hidden_only.join(".DS_Store"), b"").expect("write");
    for root in [&empty, &hidden_only] {
        let workspace = Workspace::open(root, Language::English).expect("open");
        let counts = workspace.counts().expect("counts");
        assert_eq!(
            (
                counts.papers,
                counts.concepts,
                counts.ideas,
                counts.directions,
                counts.boards
            ),
            (0, 0, 0, 0, 0),
            "{}",
            root.display()
        );
        assert!(
            fs::read_dir(root.join("Directions"))
                .expect("read_dir")
                .next()
                .is_none()
        );
        assert!(
            fs::read_dir(root.join("Boards"))
                .expect("read_dir")
                .next()
                .is_none()
        );
    }

    let requested = directory.path().join("New with examples");
    let workspace =
        Workspace::open_with_starter_data(&requested, Language::English, true).expect("open");
    assert_eq!(workspace.counts().expect("counts").directions, 7);
}

#[test]
fn local_graph_keeps_the_neighbours_of_a_rarely_linked_object() {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open(directory.path().join("Vault"), Language::English).expect("open");
    let hub_titles: Vec<String> = (0..12).map(|index| format!("Hub {index}")).collect();
    let all_links: String = hub_titles
        .iter()
        .map(|title| format!("[[{title}]]"))
        .collect::<Vec<_>>()
        .join(" ");
    for title in &hub_titles {
        create(&workspace, ObjectType::CONCEPT, title, &all_links);
    }
    let quiet = create(
        &workspace,
        ObjectType::IDEA,
        "Quiet idea",
        "See [[Quiet source]].",
    );
    let source = create(&workspace, ObjectType::PAPER, "Quiet source", "");
    let lonely = create(&workspace, ObjectType::IDEA, "Lonely idea", "");

    let truncated = workspace.graph(6).expect("graph");
    assert!(truncated.nodes.iter().all(|node| node.id != quiet.id));

    let local = workspace.local_graph(&quiet.id).expect("local graph");
    let mut ids: Vec<&str> = local.nodes.iter().map(|node| node.id.as_str()).collect();
    ids.sort_unstable();
    let mut expected = vec![quiet.id.as_str(), source.id.as_str()];
    expected.sort_unstable();
    assert_eq!(ids, expected);
    assert_eq!(local.edges.len(), 1);
    assert_eq!(local.edges[0].source, quiet.id);
    assert_eq!(local.edges[0].target, source.id);
    assert_eq!(local.total_nodes, 2);

    let hub = workspace
        .resolve_link("Hub 0")
        .expect("resolve")
        .expect("hub exists");
    let around_hub = workspace.local_graph(&hub.id).expect("local graph");
    assert_eq!(around_hub.nodes.len(), hub_titles.len());
    assert!(around_hub.nodes.iter().all(|node| node.degree > 0));

    let alone = workspace.local_graph(&lonely.id).expect("local graph");
    assert_eq!(alone.nodes.len(), 1);
    assert!(alone.edges.is_empty());
    assert!(
        workspace
            .local_graph("missing")
            .expect("local graph")
            .nodes
            .is_empty()
    );
}

#[test]
fn backups_stay_in_the_plec_folder_and_are_never_indexed() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    let workspace = Workspace::open(&root, Language::English).expect("open");
    let backup = workspace.backup_path("Attachments/paper.pdf");
    assert_eq!(
        backup,
        root.join(".plec")
            .join("backups")
            .join("Attachments")
            .join("paper.pdf")
    );
    let escaping = workspace.backup_path("../../outside/./paper.pdf");
    assert_eq!(
        escaping,
        root.join(".plec")
            .join("backups")
            .join("outside")
            .join("paper.pdf")
    );

    let copy = workspace.backup_path("Papers/Backed up.md");
    fs::create_dir_all(copy.parent().expect("parent")).expect("mkdir");
    fs::write(
        &copy,
        "---\nid: backed-up\ntype: paper\ntitle: Backed up\n---\nUnmistakable backup text.\n",
    )
    .expect("write");
    workspace.handle_file_events(std::slice::from_ref(&copy));
    workspace.refresh().expect("refresh");
    assert_eq!(workspace.counts().expect("counts").papers, 0);
    let counts = workspace.rebuild_index().expect("rebuild");
    assert_eq!(counts.papers, 0);
    assert!(
        workspace
            .search("Unmistakable", &[], 10)
            .expect("search")
            .is_empty()
    );
    assert!(
        workspace
            .resolve_link("Backed up")
            .expect("resolve")
            .is_none()
    );
    assert!(workspace.list_trash().expect("trash").is_empty());
}
