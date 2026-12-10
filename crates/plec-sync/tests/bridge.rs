use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::{Arc, Mutex};

use plec_core::{
    BoardItemDraft, BoardMove, FieldValue, Language, ObjectDetail, ObjectDraft, ObjectPatch,
    ObjectType, SyncActor, VaultChange, VaultObserver, Workspace,
};
use plec_sync::SyncError;
use plec_sync::bridge::{Bridge, LocalUpdate};
use plec_sync::doc::{AttachmentEntry, SPACE_DOC, object_doc_id};
use plec_sync::store::SyncStore;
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

struct Space {
    _directory: TempDir,
    workspace: Arc<Workspace>,
    recorder: Arc<Recorder>,
    bridge: Bridge,
    actor: SyncActor,
}

impl Space {
    fn open(seeded: bool, member: &str) -> Self {
        let directory = tempfile::tempdir().expect("tempdir");
        let root = directory.path().join("Space");
        let workspace = Workspace::open_with_starter_data(&root, Language::English, seeded)
            .expect("open space");
        let recorder = Arc::new(Recorder::default());
        workspace.subscribe(recorder.clone());
        let store = SyncStore::open(&root).expect("store");
        let bridge = Bridge::new(workspace.clone(), store).expect("bridge");
        Self {
            _directory: directory,
            workspace,
            recorder,
            bridge,
            actor: SyncActor {
                name: format!("{member} (remote)"),
                session: format!("sync:{member}"),
            },
        }
    }

    fn pump(&mut self) -> Vec<LocalUpdate> {
        let changes = std::mem::take(&mut *self.recorder.changes.lock().expect("recorder"));
        let mut updates = Vec::new();
        for change in &changes {
            updates.extend(self.bridge.on_local_change(change).expect("local change"));
        }
        updates
    }

    fn receive(&mut self, updates: &[LocalUpdate], from: &SyncActor) -> Vec<LocalUpdate> {
        let mut produced = Vec::new();
        for update in updates {
            produced.extend(
                self.bridge
                    .apply_remote(&update.doc_id, &update.update, from)
                    .expect("apply remote"),
            );
        }
        produced.extend(self.pump());
        produced
    }

    fn root(&self) -> &Path {
        self.workspace.root()
    }

    fn files(&self) -> BTreeMap<String, String> {
        let mut found = BTreeMap::new();
        for folder in ["Papers", "Concepts", "Ideas", "Directions", "Boards"] {
            collect(self.root(), &self.root().join(folder), &mut found);
        }
        found
    }

    fn read(&self, relative: &str) -> String {
        fs::read_to_string(self.workspace.absolute_path(relative)).expect("readable")
    }

    fn detail(&self, id: &str) -> ObjectDetail {
        self.workspace.get_object(id).expect("object")
    }
}

fn collect(root: &Path, folder: &Path, found: &mut BTreeMap<String, String>) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for entry in entries.filter_map(Result::ok) {
        let path = entry.path();
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        if path.is_dir() {
            collect(root, &path, found);
        } else {
            let relative = path
                .strip_prefix(root)
                .expect("inside")
                .components()
                .map(|part| part.as_os_str().to_string_lossy().into_owned())
                .collect::<Vec<_>>()
                .join("/");
            found.insert(relative, fs::read_to_string(&path).expect("text"));
        }
    }
}

fn settle(first: &mut Space, second: &mut Space, mut from_first: Vec<LocalUpdate>) {
    let mut from_second = second.pump();
    for _ in 0..10 {
        if from_first.is_empty() && from_second.is_empty() {
            return;
        }
        let first_actor = first.actor.clone();
        let second_actor = second.actor.clone();
        let next_second = second.receive(&from_first, &first_actor);
        let next_first = first.receive(&from_second, &second_actor);
        from_first = next_first;
        from_second = next_second;
    }
    panic!("the two spaces did not settle");
}

fn joined_pair() -> (Space, Space) {
    let mut first = Space::open(true, "ann");
    let mut second = Space::open(false, "bob");
    first.pump();
    let seed = first.bridge.seed_from_files().expect("seed");
    assert!(!seed.is_empty());
    settle(&mut first, &mut second, seed);
    (first, second)
}

fn note_body() -> String {
    "First paragraph about mode collapse.\n\nSecond paragraph about diversity.\n\nThird paragraph with an emoji 😀.\n".to_owned()
}

fn shared_note(first: &mut Space, second: &mut Space) -> String {
    let mut draft = ObjectDraft::titled(ObjectType::Idea, "Shared idea");
    draft.body = note_body();
    let created = first.workspace.create_object(draft).expect("create");
    let updates = first.pump();
    assert!(updates.iter().any(|update| update.doc_id == SPACE_DOC));
    assert!(
        updates
            .iter()
            .any(|update| update.doc_id == object_doc_id(&created.id))
    );
    settle(first, second, updates);
    assert_eq!(second.read(&created.path), first.read(&created.path));
    created.id
}

fn patch_body(space: &Space, id: &str, body: String) {
    let detail = space.detail(id);
    space
        .workspace
        .update_object(
            id,
            ObjectPatch {
                body: Some(body),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("update body");
}

#[test]
fn a_seeded_space_is_reproduced_file_for_file() {
    let (mut first, mut second) = joined_pair();
    assert_eq!(second.files(), first.files());
    assert_eq!(second.files().len(), 10);
    assert!(second.pump().is_empty());
    assert!(second.bridge.seed_from_files().expect("reseed").is_empty());
    assert!(first.bridge.seed_from_files().expect("reseed").is_empty());
    assert_eq!(
        second.workspace.counts().expect("counts"),
        first.workspace.counts().expect("counts")
    );
    let activity = second.workspace.list_activity(50).expect("activity");
    assert!(!activity.is_empty());
    assert!(activity.iter().all(|entry| entry.actor == "ann (remote)"));
    assert!(activity.iter().all(|entry| entry.session == "sync:ann"));
}

#[test]
fn edits_to_different_paragraphs_of_one_note_merge() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    patch_body(
        &first,
        &id,
        note_body().replace("about mode collapse", "about mode collapse, edited by Ann"),
    );
    patch_body(
        &second,
        &id,
        note_body().replace("Third paragraph", "Third paragraph, edited by Bob,"),
    );
    let from_first = first.pump();
    assert!(!from_first.is_empty());
    settle(&mut first, &mut second, from_first);
    let merged = first.detail(&id).body;
    assert_eq!(second.detail(&id).body, merged);
    assert!(merged.contains("about mode collapse, edited by Ann"));
    assert!(merged.contains("Third paragraph, edited by Bob, with an emoji"));
    assert_eq!(second.files(), first.files());
}

#[test]
fn a_field_and_a_tag_changed_on_different_sides_both_arrive() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let detail = first.detail(&id);
    let mut fields = BTreeMap::new();
    fields.insert(
        "status".to_owned(),
        Some(FieldValue::Text("developing".to_owned())),
    );
    first
        .workspace
        .update_object(
            &id,
            ObjectPatch {
                fields,
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("field");
    let detail = second.detail(&id);
    second
        .workspace
        .update_object(
            &id,
            ObjectPatch {
                tags: Some(vec!["shared".to_owned(), "тег".to_owned()]),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("tags");
    let from_first = first.pump();
    settle(&mut first, &mut second, from_first);
    for space in [&first, &second] {
        let detail = space.detail(&id);
        assert_eq!(
            detail.fields.get("status"),
            Some(&FieldValue::Text("developing".to_owned()))
        );
        assert_eq!(detail.tags, vec!["shared".to_owned(), "тег".to_owned()]);
    }
    assert_eq!(second.files(), first.files());
}

#[test]
fn a_moved_card_and_an_added_card_on_one_board_both_arrive() {
    let (mut first, mut second) = joined_pair();
    let board = first.workspace.get_board("Hypothesis").expect("board");
    let card = board.items[0].id.clone();
    first
        .workspace
        .move_board_items(
            "Hypothesis",
            &[BoardMove {
                id: card.clone(),
                x: Some(1234),
                y: Some(-56),
                ..BoardMove::default()
            }],
        )
        .expect("move");
    let (_, added) = second
        .workspace
        .add_to_board(
            "Hypothesis",
            &BoardItemDraft {
                text: Some("Added by Bob".to_owned()),
                x: Some(-900),
                y: Some(900),
                ..BoardItemDraft::default()
            },
        )
        .expect("add");
    let from_first = first.pump();
    settle(&mut first, &mut second, from_first);
    for space in [&first, &second] {
        let board = space.workspace.get_board("Hypothesis").expect("board");
        let moved = board
            .items
            .iter()
            .find(|item| item.id == card)
            .expect("moved card");
        assert_eq!((moved.x, moved.y), (1234, -56));
        assert!(board.items.iter().any(|item| item.id == added));
    }
    assert_eq!(second.files(), first.files());
}

#[test]
fn a_renamed_object_moves_on_the_other_side() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let old_path = first.detail(&id).path;
    let detail = first.detail(&id);
    first
        .workspace
        .update_object(
            &id,
            ObjectPatch {
                title: Some("Renamed idea".to_owned()),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("rename");
    let from_first = first.pump();
    settle(&mut first, &mut second, from_first);
    let renamed = second.detail(&id);
    assert_eq!(renamed.path, "Ideas/Renamed idea.md");
    assert_eq!(renamed.title, "Renamed idea");
    assert!(!second.workspace.absolute_path(&old_path).exists());
    assert_eq!(second.files(), first.files());
}

#[test]
fn a_trashed_object_is_trashed_on_the_other_side_and_can_come_back() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    first.workspace.trash_object(&id).expect("trash");
    let from_first = first.pump();
    assert!(!from_first.is_empty());
    settle(&mut first, &mut second, from_first);
    assert!(second.workspace.get_object(&id).is_err());
    assert!(
        second
            .workspace
            .list_trash()
            .expect("trash")
            .iter()
            .any(|entry| entry.id.as_deref() == Some(id.as_str()))
    );
    assert_eq!(second.files(), first.files());

    first.workspace.restore_object(&id).expect("restore");
    let from_first = first.pump();
    settle(&mut first, &mut second, from_first);
    assert_eq!(second.detail(&id).title, "Shared idea");
    assert_eq!(second.files(), first.files());
}

#[test]
fn an_outside_edit_becomes_an_update() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    let edited = second.read(&path).replace(
        "Second paragraph",
        "Second paragraph typed in another editor",
    );
    fs::write(second.workspace.absolute_path(&path), &edited).expect("outside write");
    let updates = second
        .bridge
        .on_local_change(&VaultChange::ObjectChanged { id: id.clone() })
        .expect("outside change");
    assert!(!updates.is_empty());
    let second_actor = second.actor.clone();
    first.receive(&updates, &second_actor);
    assert!(
        first
            .detail(&id)
            .body
            .contains("Second paragraph typed in another editor")
    );
}

#[test]
fn remote_writes_do_not_echo_back() {
    let (mut first, mut second) = joined_pair();
    let mut draft = ObjectDraft::titled(ObjectType::Concept, "Echo");
    draft.body = "Body".to_owned();
    let created = first.workspace.create_object(draft).expect("create");
    let updates = first.pump();
    let first_actor = first.actor.clone();
    for update in &updates {
        let produced = second
            .bridge
            .apply_remote(&update.doc_id, &update.update, &first_actor)
            .expect("apply");
        assert!(produced.is_empty());
    }
    assert!(second.workspace.absolute_path(&created.path).exists());
    let echoed = std::mem::take(&mut *second.recorder.changes.lock().expect("recorder"));
    assert!(echoed.contains(&VaultChange::ObjectChanged {
        id: created.id.clone()
    }));
    for change in &echoed {
        assert!(
            second
                .bridge
                .on_local_change(change)
                .expect("echo")
                .is_empty()
        );
    }
}

#[test]
fn an_unparseable_file_is_skipped_and_merged_once_it_parses_again() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let doc_id = object_doc_id(&id);
    let path = second.detail(&id).path;
    let good = second.read(&path);
    let broken = good.replacen("title: Shared idea", "title: [unclosed", 1);
    fs::write(second.workspace.absolute_path(&path), &broken).expect("break");
    let before = second.bridge.state_vector(&doc_id);
    let result = second
        .bridge
        .on_local_change(&VaultChange::ObjectChanged { id: id.clone() });
    assert!(matches!(result, Err(SyncError::Parse(_))), "{result:?}");
    assert_eq!(second.bridge.state_vector(&doc_id), before);

    patch_body(
        &first,
        &id,
        note_body().replace("First paragraph", "First paragraph from Ann"),
    );
    let from_first = first.pump();
    let first_actor = first.actor.clone();
    let produced = second.receive(&from_first, &first_actor);
    assert!(produced.is_empty());
    assert_eq!(second.read(&path), broken);

    let fixed = good.replace("Third paragraph", "Third paragraph fixed by Bob");
    fs::write(second.workspace.absolute_path(&path), &fixed).expect("fix");
    let updates = second
        .bridge
        .on_local_change(&VaultChange::ObjectChanged { id: id.clone() })
        .expect("parses again");
    assert!(!updates.is_empty());
    settle(&mut second, &mut first, updates);
    for space in [&first, &second] {
        let body = space.detail(&id).body;
        assert!(body.contains("First paragraph from Ann"), "{body}");
        assert!(body.contains("Third paragraph fixed by Bob"), "{body}");
    }
    assert_eq!(second.files(), first.files());
}

#[test]
fn objects_created_with_the_same_name_on_both_sides_are_both_kept() {
    let (mut first, mut second) = joined_pair();
    let ann = first
        .workspace
        .create_object(ObjectDraft::titled(ObjectType::Idea, "Twin"))
        .expect("ann's twin");
    let bob = second
        .workspace
        .create_object(ObjectDraft::titled(ObjectType::Idea, "Twin"))
        .expect("bob's twin");
    assert_eq!(ann.path, bob.path);
    let from_first = first.pump();
    settle(&mut first, &mut second, from_first);
    assert_eq!(second.files(), first.files());
    for space in [&first, &second] {
        let first_twin = space.detail(&ann.id);
        let second_twin = space.detail(&bob.id);
        assert_ne!(first_twin.path, second_twin.path);
        let mut paths = vec![first_twin.path, second_twin.path];
        paths.sort();
        assert_eq!(paths, vec!["Ideas/Twin 2.md", "Ideas/Twin.md"]);
    }
}

#[test]
fn attachments_are_reported_for_upload_and_download() {
    let (mut first, mut second) = joined_pair();
    let bytes = b"%PDF-1.7 not really a pdf".to_vec();
    fs::write(first.root().join("Attachments/paper.pdf"), &bytes).expect("attachment");
    let changes = first
        .bridge
        .local_attachment_changes()
        .expect("attachment scan");
    assert_eq!(changes.len(), 1);
    assert_eq!(changes[0].0, "Attachments/paper.pdf");
    let entry = AttachmentEntry {
        sha256: plec_core::vault::revision_of(&bytes),
        size: bytes.len() as u64,
    };
    let updates = first
        .bridge
        .attachment_uploaded("Attachments/paper.pdf", &entry)
        .expect("uploaded");
    assert!(
        first
            .bridge
            .local_attachment_changes()
            .expect("rescan")
            .is_empty()
    );
    assert!(first.bridge.attachment_needs().is_empty());
    settle(&mut first, &mut second, updates);
    assert_eq!(
        second.bridge.attachment_needs(),
        vec![("Attachments/paper.pdf".to_owned(), entry.clone())]
    );
    fs::write(second.root().join("Attachments/paper.pdf"), &bytes).expect("download");
    second
        .bridge
        .attachment_downloaded("Attachments/paper.pdf", &entry)
        .expect("downloaded");
    assert!(second.bridge.attachment_needs().is_empty());
    assert!(
        second
            .bridge
            .local_attachment_changes()
            .expect("scan")
            .is_empty()
    );
}

#[test]
fn documents_survive_a_restart_of_the_bridge() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    for space in [&mut first, &mut second] {
        let store = SyncStore::open(space.workspace.root()).expect("store");
        space.bridge.save_dirty().expect("save");
        let reopened = Bridge::new(space.workspace.clone(), store).expect("reopen");
        space.bridge = reopened;
    }
    assert!(first.bridge.known_doc_ids().contains(&object_doc_id(&id)));
    assert!(first.bridge.seed_from_files().expect("reseed").is_empty());
    patch_body(&second, &id, "Rewritten after restart.\n".to_owned());
    let from_second = second.pump();
    settle(&mut second, &mut first, from_second);
    assert_eq!(first.detail(&id).body, "Rewritten after restart.\n");
}

fn save(space: &mut Space) {
    space.bridge.save_dirty().expect("save");
}

fn reopen(space: &mut Space) {
    let store = SyncStore::open(space.workspace.root()).expect("store");
    space.bridge = Bridge::new(space.workspace.clone(), store).expect("reopen");
}

fn restart(space: &mut Space) {
    reopen(space);
    let actor = space.actor.clone();
    assert!(space.bridge.recover(&actor).is_empty());
}

fn edit_and_pump(space: &mut Space, id: &str, edit: impl Fn(&str) -> String) -> Vec<LocalUpdate> {
    let body = space.detail(id).body;
    patch_body(space, id, edit(&body));
    space.pump()
}

#[test]
fn a_crash_right_after_remote_edits_does_not_duplicate_text() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    save(&mut second);
    reopen(&mut second);
    second.pump();
    let mut remote = edit_and_pump(&mut first, &id, |body| {
        body.replace("Second paragraph", "Second paragraph, first remote edit,")
    });
    remote.extend(edit_and_pump(&mut first, &id, |body| {
        format!("{body}A paragraph added remotely.\n")
    }));
    let first_actor = first.actor.clone();
    for update in &remote {
        second
            .bridge
            .apply_remote(&update.doc_id, &update.update, &first_actor)
            .expect("apply");
    }
    second.pump();
    let written = second.read(&path);
    assert!(written.contains("A paragraph added remotely."));
    reopen(&mut second);
    let mut produced = Vec::new();
    for update in &remote {
        produced.extend(
            second
                .bridge
                .apply_remote(&update.doc_id, &update.update, &first_actor)
                .expect("replay"),
        );
    }
    produced.extend(second.pump());
    produced.extend(second.bridge.seed_from_files().expect("seed"));
    assert!(produced.is_empty(), "remote text came back as local edits");
    assert_eq!(second.read(&path), written);
    assert_eq!(second.detail(&id).body, first.detail(&id).body);
}

#[test]
fn a_crash_after_saving_but_before_writing_the_file_is_finished_on_restart() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    save(&mut second);
    restart(&mut second);
    second.pump();
    let remote = edit_and_pump(&mut first, &id, |body| {
        format!("{body}Saved but not yet written.\n")
    });
    let first_actor = first.actor.clone();
    for update in &remote {
        second
            .bridge
            .receive_remote(&update.doc_id, &update.update, &first_actor)
            .expect("receive");
    }
    second.bridge.persist().expect("persist");
    assert!(!second.read(&path).contains("Saved but not yet written."));
    reopen(&mut second);
    let mut produced = second.bridge.recover(&first_actor);
    assert!(second.read(&path).contains("Saved but not yet written."));
    produced.extend(second.pump());
    for update in &remote {
        produced.extend(
            second
                .bridge
                .apply_remote(&update.doc_id, &update.update, &first_actor)
                .expect("replay"),
        );
    }
    produced.extend(second.pump());
    produced.extend(second.bridge.seed_from_files().expect("seed"));
    assert!(
        produced.is_empty(),
        "the unwritten remote text was reverted or doubled"
    );
    assert_eq!(second.detail(&id).body, first.detail(&id).body);
    assert!(
        !second
            .workspace
            .root()
            .join(".plec/sync/unwritten.json")
            .exists()
    );
}

#[cfg(unix)]
fn set_writable(folder: &Path, writable: bool) {
    use std::os::unix::fs::PermissionsExt;
    let mode = if writable { 0o755 } else { 0o555 };
    fs::set_permissions(folder, fs::Permissions::from_mode(mode)).expect("permissions");
}

#[cfg(unix)]
#[test]
fn a_failed_file_write_keeps_the_old_base_and_is_retried() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    let folder = second.workspace.absolute_path("Ideas");
    let first_actor = first.actor.clone();
    set_writable(&folder, false);
    let one = edit_and_pump(&mut first, &id, |body| {
        body.replace("First paragraph", "First paragraph, remote edit one,")
    });
    let mut produced = second.receive(&one, &first_actor);
    let two = edit_and_pump(&mut first, &id, |body| format!("{body}Remote edit two.\n"));
    produced.extend(second.receive(&two, &first_actor));
    let unchanged = second.read(&path);
    set_writable(&folder, true);
    assert!(
        produced.is_empty(),
        "the unwritten remote text came back as local deletions"
    );
    assert!(!unchanged.contains("remote edit one"));
    assert!(!second.bridge.take_problems().is_empty());
    produced.extend(second.bridge.retry_renders());
    produced.extend(second.pump());
    assert!(produced.is_empty());
    assert_eq!(second.detail(&id).body, first.detail(&id).body);
    assert!(second.read(&path).contains("Remote edit two."));
}

#[cfg(unix)]
#[test]
fn documents_that_fail_to_save_stay_unsaved_and_their_files_wait() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    save(&mut second);
    let docs = second.root().join(".plec/sync/docs");
    let first_actor = first.actor.clone();
    let remote = edit_and_pump(&mut first, &id, |body| {
        format!("{body}Waits for the disk.\n")
    });
    set_writable(&docs, false);
    for update in &remote {
        second
            .bridge
            .receive_remote(&update.doc_id, &update.update, &first_actor)
            .expect("receive");
    }
    let first_try = second.bridge.persist();
    let second_try = second.bridge.save_dirty();
    set_writable(&docs, true);
    assert!(first_try.is_err());
    assert!(second_try.is_err(), "a failed save forgot the document");
    assert!(!second.read(&path).contains("Waits for the disk."));
    second.bridge.persist().expect("persist");
    let mut produced = second.bridge.render_received();
    produced.extend(second.pump());
    assert!(produced.is_empty());
    assert!(second.read(&path).contains("Waits for the disk."));
    restart(&mut second);
    assert!(second.bridge.seed_from_files().expect("seed").is_empty());
    assert_eq!(second.detail(&id).body, first.detail(&id).body);
}

fn rename(space: &mut Space, id: &str, title: &str) -> Vec<LocalUpdate> {
    let detail = space.detail(id);
    space
        .workspace
        .update_object(
            id,
            ObjectPatch {
                title: Some(title.to_owned()),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("rename");
    space.pump()
}

#[test]
fn a_remote_rename_keeps_an_outside_edit_that_was_not_seen_yet() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    let edited = second.read(&path).replace(
        "Second paragraph",
        "Second paragraph typed in another editor",
    );
    fs::write(second.workspace.absolute_path(&path), &edited).expect("outside write");
    let from_first = rename(&mut first, &id, "Renamed idea");
    let first_actor = first.actor.clone();
    let produced = second.receive(&from_first, &first_actor);
    let renamed = second.detail(&id);
    assert_eq!(renamed.path, "Ideas/Renamed idea.md");
    assert!(
        renamed.body.contains("typed in another editor"),
        "{}",
        renamed.body
    );
    assert!(!produced.is_empty());
    settle(&mut second, &mut first, produced);
    assert!(first.detail(&id).body.contains("typed in another editor"));
    assert_eq!(second.files(), first.files());
}

#[test]
fn a_remote_rename_leaves_a_file_that_does_not_parse_alone() {
    let (mut first, mut second) = joined_pair();
    let id = shared_note(&mut first, &mut second);
    let path = second.detail(&id).path;
    let broken = second
        .read(&path)
        .replacen("title: Shared idea", "title: [half typed", 1);
    fs::write(second.workspace.absolute_path(&path), &broken).expect("outside write");
    let from_first = rename(&mut first, &id, "Renamed idea");
    let first_actor = first.actor.clone();
    for update in &from_first {
        second
            .bridge
            .apply_remote(&update.doc_id, &update.update, &first_actor)
            .expect("apply");
    }
    let files = second.files();
    assert!(
        files.values().any(|text| *text == broken),
        "the half typed file was overwritten"
    );
}
