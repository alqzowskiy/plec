use std::fs;
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use plec_core::{
    BoardItemDraft, Language, ObjectDraft, ObjectPatch, ObjectType, PlecError, VaultChange,
    VaultObserver, Workspace,
};
use tempfile::TempDir;

const PATIENCE: Duration = Duration::from_secs(10);
const WATCHER_WARM_UP: Duration = Duration::from_millis(400);

struct Recorder {
    sender: Mutex<Sender<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: &[VaultChange]) {
        let sender = self.sender.lock().expect("recorder lock");
        for change in changes {
            let _ = sender.send(change.clone());
        }
    }
}

fn watched_vault() -> (TempDir, Arc<Workspace>, Receiver<VaultChange>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open_with_starter_data(directory.path().join("Vault"), Language::English, true)
            .expect("open");
    let (sender, receiver) = mpsc::channel();
    workspace.subscribe(Arc::new(Recorder {
        sender: Mutex::new(sender),
    }));
    workspace.start_watching().expect("watch");
    thread::sleep(WATCHER_WARM_UP);
    (directory, workspace, receiver)
}

fn wait_for(receiver: &Receiver<VaultChange>, wanted: impl Fn(&VaultChange) -> bool) -> Duration {
    let started = Instant::now();
    loop {
        let remaining = PATIENCE
            .checked_sub(started.elapsed())
            .expect("the expected vault change never arrived");
        match receiver.recv_timeout(remaining) {
            Ok(change) if wanted(&change) => return started.elapsed(),
            Ok(_) => {}
            Err(_) => panic!("the expected vault change never arrived"),
        }
    }
}

fn object_changed(id: &str) -> impl Fn(&VaultChange) -> bool + '_ {
    move |change| matches!(change, VaultChange::ObjectChanged { id: changed } if changed == id)
}

#[test]
fn external_edits_reach_the_index_and_observers() {
    let (_directory, workspace, receiver) = watched_vault();
    let external = "---\nid: external-note\ntype: concept\ntitle: Written Elsewhere\ncreated: 2026-01-01T00:00:00Z\nupdated: 2026-01-01T00:00:00Z\n---\n\nFirst version mentions zebrafish.\n";
    let file = workspace.absolute_path("Concepts/Written Elsewhere.md");
    fs::write(&file, external).expect("external write");
    wait_for(&receiver, object_changed("external-note"));
    let found = workspace.search("zebrafish", &[], 5).expect("search");
    assert_eq!(found[0].id, "external-note");

    fs::write(&file, external.replace("zebrafish", "axolotl")).expect("external edit");
    wait_for(&receiver, object_changed("external-note"));
    assert!(
        workspace
            .search("zebrafish", &[], 5)
            .expect("search")
            .is_empty()
    );
    assert_eq!(
        workspace.search("axolotl", &[], 5).expect("search")[0].id,
        "external-note"
    );

    fs::remove_file(&file).expect("external delete");
    wait_for(
        &receiver,
        |change| matches!(change, VaultChange::ObjectRemoved { id } if id == "external-note"),
    );
    assert_eq!(
        workspace
            .get_object("external-note")
            .expect_err("removed")
            .code(),
        "not_found"
    );
}

#[test]
fn changes_from_a_second_process_appear_without_restart() {
    let (_directory, application, receiver) = watched_vault();
    let server = Workspace::open(application.root(), Language::English).expect("second open");

    let paper = server
        .create_object(ObjectDraft::titled(
            ObjectType::PAPER,
            "Imported by the server",
        ))
        .expect("create");
    let latency = wait_for(&receiver, object_changed(&paper.id));
    assert!(latency < Duration::from_secs(3), "took {latency:?}");
    assert_eq!(
        application.get_object(&paper.id).expect("visible").title,
        "Imported by the server"
    );

    let draft = BoardItemDraft {
        object_id: Some(paper.id.clone()),
        section: Some("Diagnosis".into()),
        ..BoardItemDraft::default()
    };
    server.add_to_board("Pipeline", &draft).expect("add");
    wait_for(
        &receiver,
        |change| matches!(change, VaultChange::BoardChanged { path } if path == "Boards/Pipeline.canvas"),
    );
    let board = application.get_board("Pipeline").expect("board");
    assert_eq!(board.items.len(), 1);
    assert_eq!(
        board.items[0]
            .object
            .as_ref()
            .map(|object| object.id.as_str()),
        Some(paper.id.as_str())
    );

    let renamed = server
        .update_object(
            &paper.id,
            ObjectPatch {
                title: Some("Renamed by the server".into()),
                ..ObjectPatch::default()
            },
            &paper.revision,
        )
        .expect("rename");
    wait_for(&receiver, object_changed(&paper.id));
    thread::sleep(Duration::from_millis(700));
    let seen = application.get_object(&paper.id).expect("still visible");
    assert_eq!(seen.title, "Renamed by the server");
    assert_eq!(seen.path, renamed.path);

    server.trash_object(&paper.id).expect("trash");
    wait_for(
        &receiver,
        |change| matches!(change, VaultChange::ObjectRemoved { id } if *id == paper.id),
    );
    assert_eq!(
        application.get_object(&paper.id).expect_err("gone").code(),
        "not_found"
    );
}

#[test]
fn stale_revision_is_rejected_after_another_writer_wins() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    let first = Workspace::open(&root, Language::English).expect("open");
    let second = Workspace::open(&root, Language::English).expect("second open");
    let idea = first
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Contended"))
        .expect("create");
    second.refresh().expect("refresh");

    let winner = second
        .update_object(
            &idea.id,
            ObjectPatch {
                body: Some("Second writer".into()),
                ..ObjectPatch::default()
            },
            &idea.revision,
        )
        .expect("first update wins");
    let loser = first.update_object(
        &idea.id,
        ObjectPatch {
            body: Some("First writer".into()),
            ..ObjectPatch::default()
        },
        &idea.revision,
    );
    assert_eq!(
        loser,
        Err(PlecError::RevisionConflict {
            current_revision: winner.revision.clone()
        })
    );
    let retried = first
        .update_object(
            &idea.id,
            ObjectPatch {
                body: Some("First writer after re-reading".into()),
                ..ObjectPatch::default()
            },
            &winner.revision,
        )
        .expect("retry with the current revision");
    assert_eq!(retried.body, "First writer after re-reading\n");
}

#[test]
fn external_edit_invalidates_a_revision_even_before_the_watcher_runs() {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open(directory.path().join("Vault"), Language::English).expect("open");
    let idea = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Edited outside"))
        .expect("create");
    let file = workspace.absolute_path(&idea.path);
    let mut text = fs::read_to_string(&file).expect("read");
    text.push_str("\nA line typed in another editor.\n");
    fs::write(&file, text).expect("external edit");

    let result = workspace.update_object(
        &idea.id,
        ObjectPatch {
            body: Some("Would overwrite".into()),
            ..ObjectPatch::default()
        },
        &idea.revision,
    );
    assert!(matches!(result, Err(PlecError::RevisionConflict { .. })));
    assert!(
        fs::read_to_string(&file)
            .expect("read")
            .contains("typed in another editor")
    );
}
