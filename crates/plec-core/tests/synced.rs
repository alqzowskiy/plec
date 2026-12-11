use std::fs;
use std::sync::{Arc, Mutex};

use plec_core::board::{Canvas, CanvasNode};
use plec_core::workspace::SyncActor;
use plec_core::{
    ActivityAction, Language, ObjectDraft, ObjectPatch, ObjectType, VaultChange, VaultObserver,
    Workspace,
};
use tempfile::TempDir;

#[derive(Default)]
struct Recorder {
    changes: Mutex<Vec<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: &[VaultChange]) {
        self.changes
            .lock()
            .expect("recorder")
            .extend_from_slice(changes);
    }
}

impl Recorder {
    fn take(&self) -> Vec<VaultChange> {
        std::mem::take(&mut *self.changes.lock().expect("recorder"))
    }
}

fn open_space() -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open(directory.path().join("Space"), Language::English).expect("open space");
    (directory, workspace)
}

fn ann() -> SyncActor {
    SyncActor {
        name: "Ann Lee".to_owned(),
        session: "sync:user_ann".to_owned(),
    }
}

fn read(workspace: &Workspace, relative: &str) -> String {
    fs::read_to_string(workspace.absolute_path(relative)).expect("readable file")
}

fn remote_document(workspace: &Workspace, title: &str) -> plec_core::ObjectDocument {
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, title))
        .expect("template");
    let (path, mut document) = workspace
        .object_document(&created.id)
        .expect("load")
        .expect("exists");
    workspace.trash_object(&created.id).expect("trash template");
    workspace.delete_trash_entry(&path).expect("purge template");
    document.id = format!("{}-remote", created.id);
    document
}

#[test]
fn a_synced_object_is_created_updated_and_recorded_under_its_actor() {
    let (_directory, workspace) = open_space();
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    let mut document = remote_document(&workspace, "Shared note");
    recorder.take();

    let path = workspace
        .write_synced_object("Ideas/Shared note.md", &document, &ann())
        .expect("create");
    assert_eq!(path, "Ideas/Shared note.md");
    assert!(read(&workspace, &path).contains("title: Shared note"));
    assert_eq!(
        workspace
            .object_summary(&document.id)
            .expect("summary")
            .expect("indexed")
            .path,
        path
    );
    assert_eq!(
        recorder.take(),
        vec![VaultChange::ObjectChanged {
            id: document.id.clone()
        }]
    );
    let activity = workspace.list_activity(10).expect("activity");
    assert_eq!(activity.len(), 1);
    assert_eq!(activity[0].actor, "Ann Lee");
    assert_eq!(activity[0].session, "sync:user_ann");
    assert_eq!(activity[0].action, ActivityAction::Created);
    assert_eq!(activity[0].object_id.as_deref(), Some(document.id.as_str()));

    document.body = "Changed remotely.\n".to_owned();
    let path = workspace
        .write_synced_object(&path, &document, &ann())
        .expect("update");
    assert!(read(&workspace, &path).ends_with("Changed remotely.\n"));
    let activity = workspace.list_activity(10).expect("activity");
    assert_eq!(activity.len(), 2);
    assert_eq!(activity[0].action, ActivityAction::Updated);
    assert_eq!(recorder.take().len(), 1);

    let again = workspace
        .write_synced_object(&path, &document, &ann())
        .expect("unchanged");
    assert_eq!(again, path);
    assert_eq!(workspace.list_activity(10).expect("activity").len(), 2);
    assert!(recorder.take().is_empty());

    workspace
        .undo_activity(&workspace.list_activity(10).expect("activity")[0].id)
        .expect("a synced change can be undone locally");
    assert!(!read(&workspace, &path).contains("Changed remotely."));
}

#[test]
fn a_path_owned_by_another_object_gets_a_suffix() {
    let (_directory, workspace) = open_space();
    let local = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Same name"))
        .expect("local object");
    let local_text = read(&workspace, &local.path);
    let remote = remote_document(&workspace, "Same name");
    let path = workspace
        .write_synced_object(&local.path, &remote, &ann())
        .expect("write");
    assert_eq!(path, "Ideas/Same name 2.md");
    assert_eq!(read(&workspace, &local.path), local_text);
    assert_eq!(
        workspace
            .object_summary(&remote.id)
            .expect("summary")
            .expect("indexed")
            .path,
        path
    );
}

#[test]
fn writing_an_object_that_lives_elsewhere_moves_it() {
    let (_directory, workspace) = open_space();
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Wanderer"))
        .expect("object");
    let (_, document) = workspace
        .object_document(&created.id)
        .expect("load")
        .expect("exists");
    let path = workspace
        .write_synced_object("Ideas/Moved/Wanderer.md", &document, &ann())
        .expect("write");
    assert_eq!(path, "Ideas/Moved/Wanderer.md");
    assert!(!workspace.absolute_path(&created.path).exists());
    assert_eq!(workspace.counts().expect("counts").ideas, 1);
    assert_eq!(
        workspace
            .object_summary(&created.id)
            .expect("summary")
            .expect("indexed")
            .path,
        path
    );
}

#[test]
fn files_are_moved_and_reindexed() {
    let (_directory, workspace) = open_space();
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::CONCEPT, "Entropy"))
        .expect("object");
    recorder.take();
    let moved = workspace
        .move_synced_file(&created.path, "Concepts/Physics/Entropy.md", &ann())
        .expect("move");
    assert_eq!(moved, "Concepts/Physics/Entropy.md");
    assert!(!workspace.absolute_path(&created.path).exists());
    assert_eq!(
        workspace
            .object_summary(&created.id)
            .expect("summary")
            .expect("indexed")
            .path,
        moved
    );
    assert!(recorder.take().contains(&VaultChange::ObjectChanged {
        id: created.id.clone()
    }));

    let other = workspace
        .create_object(ObjectDraft::titled(ObjectType::CONCEPT, "Other"))
        .expect("other");
    let blocked = workspace
        .move_synced_file(&other.path, &moved, &ann())
        .expect("move onto a taken path");
    assert_eq!(blocked, "Concepts/Physics/Entropy 2.md");

    let board = workspace.create_board("Plan", &[]).expect("board");
    let renamed = workspace
        .move_synced_file(&board.path, "Boards/Roadmap.canvas", &ann())
        .expect("move board");
    assert_eq!(renamed, "Boards/Roadmap.canvas");
    let boards: Vec<String> = workspace
        .list_boards()
        .expect("boards")
        .into_iter()
        .map(|board| board.path)
        .collect();
    assert_eq!(boards, vec!["Boards/Roadmap.canvas"]);
    let activity = workspace.list_activity(10).expect("activity");
    assert_eq!(activity[0].action, ActivityAction::BoardRenamed);
    assert_eq!(activity[0].actor, "Ann Lee");
}

#[test]
fn synced_boards_are_written_read_and_trashed() {
    let (_directory, workspace) = open_space();
    assert_eq!(
        workspace
            .board_canvas("Boards/Missing.canvas")
            .expect("missing board"),
        None
    );
    let mut canvas = Canvas::default();
    canvas.nodes.push(CanvasNode::text_card("Hello", 0, 0));
    let path = workspace
        .write_synced_board("Boards/Shared.canvas", &canvas, &ann())
        .expect("write board");
    assert_eq!(path, "Boards/Shared.canvas");
    assert_eq!(
        workspace.board_canvas(&path).expect("read"),
        Some(canvas.clone())
    );
    assert_eq!(workspace.list_boards().expect("boards").len(), 1);
    let activity = workspace.list_activity(10).expect("activity");
    assert_eq!(activity[0].action, ActivityAction::BoardCreated);
    workspace
        .write_synced_board(&path, &canvas, &ann())
        .expect("unchanged");
    assert_eq!(workspace.list_activity(10).expect("activity").len(), 1);

    workspace
        .trash_synced_board(&path, &ann())
        .expect("trash board");
    assert!(workspace.list_boards().expect("boards").is_empty());
    assert_eq!(workspace.list_trash().expect("trash").len(), 1);
    assert_eq!(
        workspace.list_activity(10).expect("activity")[0].action,
        ActivityAction::BoardTrashed
    );
}

#[test]
fn objects_are_trashed_and_restored_by_id() {
    let (_directory, workspace) = open_space();
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::PAPER, "Going away"))
        .expect("object");
    workspace
        .set_synced_trashed(&created.id, true, &ann())
        .expect("trash");
    assert!(
        workspace
            .object_summary(&created.id)
            .expect("summary")
            .is_none()
    );
    assert_eq!(workspace.list_trash().expect("trash").len(), 1);
    workspace
        .set_synced_trashed(&created.id, true, &ann())
        .expect("trashing twice does nothing");
    workspace
        .set_synced_trashed(&created.id, false, &ann())
        .expect("restore");
    assert_eq!(
        workspace
            .object_summary(&created.id)
            .expect("summary")
            .expect("restored")
            .path,
        created.path
    );
    workspace
        .set_synced_trashed(&created.id, false, &ann())
        .expect("restoring twice does nothing");
    let actions: Vec<ActivityAction> = workspace
        .list_activity(10)
        .expect("activity")
        .into_iter()
        .map(|entry| entry.action)
        .collect();
    assert_eq!(
        actions,
        vec![ActivityAction::Restored, ActivityAction::Trashed]
    );
}

#[test]
fn object_documents_are_read_by_id() {
    let (_directory, workspace) = open_space();
    assert_eq!(workspace.object_document("nope").expect("missing"), None);
    let created = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Readable"))
        .expect("object");
    let (path, document) = workspace
        .object_document(&created.id)
        .expect("load")
        .expect("exists");
    assert_eq!(path, created.path);
    assert_eq!(document.id, created.id);
    assert_eq!(document.title, "Readable");
}

#[test]
fn the_global_actor_is_left_alone() {
    let (_directory, workspace) = open_space();
    workspace.set_actor("Claude", "mcp-session");
    let document = remote_document(&workspace, "Remote");
    workspace
        .write_synced_object("Ideas/Remote.md", &document, &ann())
        .expect("write");
    let local = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Local"))
        .expect("local");
    workspace
        .update_object(
            &local.id,
            ObjectPatch {
                body: Some("Agent text".to_owned()),
                ..ObjectPatch::default()
            },
            &local.revision,
        )
        .expect("update");
    let actors: Vec<(String, String)> = workspace
        .list_activity(20)
        .expect("activity")
        .into_iter()
        .map(|entry| (entry.actor, entry.session))
        .collect();
    assert_eq!(actors[0], ("Claude".to_owned(), "mcp-session".to_owned()));
    assert_eq!(actors[1], ("Claude".to_owned(), "mcp-session".to_owned()));
    assert!(actors.contains(&("Ann Lee".to_owned(), "sync:user_ann".to_owned())));
}
