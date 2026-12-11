use std::fs;
use std::sync::{Arc, Mutex};

use plec_core::{
    ActivityAction, BoardItemDraft, Language, ListQuery, ObjectDraft, ObjectPatch, ObjectType,
    RelationType, SubjectKind, VaultChange, VaultObserver, Workspace,
};
use tempfile::TempDir;

fn open_vault() -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open_with_starter_data(directory.path().join("Vault"), Language::English, true)
            .expect("open");
    (directory, workspace)
}

fn read_file(workspace: &Workspace, relative: &str) -> String {
    fs::read_to_string(workspace.absolute_path(relative)).expect("vault file is readable")
}

fn idea_titles(workspace: &Workspace) -> Vec<String> {
    workspace
        .list_objects(&ListQuery {
            object_type: Some(ObjectType::IDEA),
            ..ListQuery::default()
        })
        .expect("list")
        .items
        .into_iter()
        .map(|item| item.title)
        .collect()
}

#[test]
fn nothing_is_recorded_without_an_actor() {
    let (_directory, workspace) = open_vault();
    workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Mine"))
        .expect("create");
    assert!(workspace.list_activity(50).expect("list").is_empty());
}

#[test]
fn a_created_object_is_recorded_and_undone() {
    let (_directory, workspace) = open_vault();
    let before = idea_titles(&workspace);
    workspace.set_actor("Claude Desktop", "session-1");
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "From the agent"))
        .expect("create");

    let listed = workspace.list_activity(50).expect("list");
    assert_eq!(listed.len(), 1);
    let entry = &listed[0];
    assert_eq!(entry.actor, "Claude Desktop");
    assert_eq!(entry.session, "session-1");
    assert_eq!(entry.action, ActivityAction::Created);
    assert_eq!(entry.subject, "From the agent");
    assert_eq!(entry.subject_kind, SubjectKind::Idea);
    assert_eq!(entry.object_id.as_deref(), Some(created.id.as_str()));
    assert_eq!(entry.path, created.path);
    assert!(!entry.undone);

    let undone = workspace.undo_activity(&entry.id).expect("undo");
    assert!(undone.undone);
    assert!(!workspace.absolute_path(&created.path).exists());
    assert_eq!(idea_titles(&workspace), before);
    assert!(workspace.get_object(&created.id).is_err());
    assert!(workspace.list_activity(50).expect("list")[0].undone);
    assert_eq!(
        workspace
            .undo_activity(&entry.id)
            .map(|_| ())
            .map_err(|error| error.code()),
        Err("invalid_argument")
    );
    assert_eq!(workspace.list_activity(50).expect("list").len(), 1);
}

#[test]
fn an_update_with_a_rename_is_undone_together_with_rewritten_links() {
    let (_directory, workspace) = open_vault();
    let concept = workspace
        .create_object(ObjectDraft::titled(ObjectType::CONCEPT, "Entropy collapse"))
        .expect("concept");
    let mut referring = ObjectDraft::titled(ObjectType::IDEA, "Referring idea");
    referring.body = "See [[Entropy collapse]] for details.".to_owned();
    let referring = workspace.create_object(referring).expect("idea");
    let concept_text = read_file(&workspace, &concept.path);
    let referring_text = read_file(&workspace, &referring.path);

    workspace.set_actor("Codex", "session-2");
    let renamed = workspace
        .update_object(
            &concept.id,
            ObjectPatch {
                title: Some("Diversity collapse".to_owned()),
                body: Some("Rewritten by the agent.".to_owned()),
                ..ObjectPatch::default()
            },
            &concept.revision,
        )
        .expect("update");
    assert_ne!(renamed.path, concept.path);
    assert!(read_file(&workspace, &referring.path).contains("[[Diversity collapse]]"));

    let listed = workspace.list_activity(50).expect("list");
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].action, ActivityAction::Updated);
    assert_eq!(listed[0].subject, "Diversity collapse");
    assert_eq!(listed[0].subject_kind, SubjectKind::Concept);
    assert!(listed[0].file_count >= 3, "{:?}", listed[0]);

    workspace.undo_activity(&listed[0].id).expect("undo");
    assert!(!workspace.absolute_path(&renamed.path).exists());
    assert_eq!(read_file(&workspace, &concept.path), concept_text);
    assert_eq!(read_file(&workspace, &referring.path), referring_text);
    let restored = workspace.get_object(&concept.id).expect("restored");
    assert_eq!(restored.title, "Entropy collapse");
    assert_eq!(restored.revision, concept.revision);
    let idea = workspace.get_object(&referring.id).expect("idea");
    assert_eq!(idea.links.len(), 1);
    assert_eq!(idea.revision, referring.revision);
}

#[test]
fn undo_is_refused_when_the_file_changed_afterwards() {
    let (_directory, workspace) = open_vault();
    workspace.set_actor("Cursor", "session-3");
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Edited later"))
        .expect("create");
    let first = workspace.list_activity(50).expect("list")[0].clone();
    let updated = workspace
        .update_object(
            &created.id,
            ObjectPatch {
                tags: Some(vec!["later".to_owned()]),
                ..ObjectPatch::default()
            },
            &created.revision,
        )
        .expect("update");

    let refused = workspace.undo_activity(&first.id).expect_err("conflict");
    assert_eq!(refused.code(), "invalid_argument");
    assert!(refused.to_string().contains("undo the later changes first"));
    assert_eq!(
        workspace
            .get_object(&created.id)
            .expect("still there")
            .revision,
        updated.revision
    );

    let summary = workspace
        .undo_activity_session("session-3")
        .expect("session undo");
    assert_eq!(summary.undone, 2);
    assert_eq!(summary.skipped, 0);
    assert!(workspace.get_object(&created.id).is_err());
    assert!(
        workspace
            .list_activity(50)
            .expect("list")
            .iter()
            .all(|entry| entry.undone)
    );
}

#[test]
fn trash_links_and_board_changes_are_recorded_and_undone() {
    let (_directory, workspace) = open_vault();
    let paper = workspace
        .create_object(ObjectDraft::titled(ObjectType::PAPER, "A paper"))
        .expect("paper");
    let idea = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "An idea"))
        .expect("idea");
    let board_before = read_file(&workspace, "Boards/Pipeline.canvas");
    let trash_before = workspace.list_trash().expect("trash").len();

    workspace.set_actor("Gemini CLI", "session-4");
    workspace
        .link_objects(&paper.id, &idea.id, RelationType::Supports)
        .expect("link");
    workspace
        .add_to_board(
            "Pipeline",
            &BoardItemDraft {
                object_id: Some(paper.id.clone()),
                section: Some("diagnose".to_owned()),
                ..BoardItemDraft::default()
            },
        )
        .expect("add");
    workspace.trash_object(&idea.id).expect("trash");

    let listed = workspace.list_activity(50).expect("list");
    let actions: Vec<ActivityAction> = listed.iter().map(|entry| entry.action).collect();
    assert_eq!(
        actions,
        vec![
            ActivityAction::Trashed,
            ActivityAction::BoardChanged,
            ActivityAction::Linked
        ]
    );
    assert_eq!(listed[0].subject, "An idea");
    assert_eq!(listed[0].subject_kind, SubjectKind::Idea);
    assert_eq!(listed[1].subject, "Pipeline");
    assert_eq!(listed[1].subject_kind, SubjectKind::Board);
    assert_eq!(listed[2].subject, "A paper");

    let summary = workspace
        .undo_activity_session("session-4")
        .expect("session undo");
    assert_eq!(summary.undone, 3);
    assert_eq!(workspace.list_trash().expect("trash").len(), trash_before);
    assert_eq!(
        read_file(&workspace, "Boards/Pipeline.canvas"),
        board_before
    );
    let restored_paper = workspace.get_object(&paper.id).expect("paper");
    assert!(restored_paper.relations.is_empty());
    assert!(restored_paper.boards.is_empty());
    assert_eq!(
        workspace.get_object(&idea.id).expect("idea").revision,
        idea.revision
    );
}

#[derive(Default)]
struct Recorder {
    changes: Mutex<Vec<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: &[VaultChange]) {
        self.changes
            .lock()
            .expect("recorder lock")
            .extend_from_slice(changes);
    }
}

impl Recorder {
    fn take(&self) -> Vec<VaultChange> {
        std::mem::take(&mut *self.changes.lock().expect("recorder lock"))
    }
}

#[test]
fn a_change_recorded_by_another_process_is_announced() {
    let (_directory, app) = open_vault();
    let recorder = Arc::new(Recorder::default());
    app.subscribe(recorder.clone());
    let agent = Workspace::open(app.root(), Language::English).expect("agent");
    agent.set_actor("Claude Code", "session-5");
    agent
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "From elsewhere"))
        .expect("create");
    let activity = app.root().join(".plec").join("activity");

    app.handle_file_events(&[activity.join("log.jsonl")]);
    assert_eq!(recorder.take(), vec![VaultChange::ActivityChanged]);

    app.handle_file_events(&[activity.join("changes").join("saved.json")]);
    assert!(recorder.take().is_empty());
}
