#![cfg(unix)]

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use plec_core::frontmatter::render_object;
use plec_core::vault::{VaultFileKind, classify};
use plec_core::{
    FieldDraft, FieldKind, FieldValue, Language, ObjectDraft, ObjectPatch, ObjectType,
    SpaceDescription, SyncActor, TypeDefinition, TypeDraft, TypePatch, VaultChange, VaultObserver,
    Workspace,
};
use plec_sync::SyncError;
use plec_sync::api::Api;
use plec_sync::bridge::{Bridge, LocalUpdate};
use plec_sync::doc::{
    SPACE_DOC, SpaceEntry, new_doc, object_entries, read_object, read_object_in, set_object_entry,
    set_space_file, set_space_name, space_file, space_name, write_object,
};
use plec_sync::fake_server::FakeServer;
use plec_sync::session::{
    Presence, Session, SessionConfig, SessionObserver, SyncStatus, TokenProvider,
};
use plec_sync::store::SyncStore;
use tempfile::TempDir;
use yrs::Transact;

const SPACE: &str = "6c1d9d9f-2222-4b54-8e1d-7f2f9f2e3b22";
const CONVERGE: Duration = Duration::from_secs(15);

struct Tokens(String);

impl TokenProvider for Tokens {
    fn access_token(&self) -> Result<String, SyncError> {
        Ok(format!("token-{}", self.0))
    }

    fn refresh(&self) -> Result<String, SyncError> {
        Ok(format!("token-{}", self.0))
    }
}

#[derive(Default)]
struct Watcher {
    problems: Mutex<Vec<String>>,
}

impl SessionObserver for Watcher {
    fn status_changed(&self, _status: SyncStatus) {}

    fn presence_changed(&self, _members: Vec<Presence>) {}

    fn remote_objects_changed(&self, _object_ids: Vec<String>) {}

    fn problems_reported(&self, problems: Vec<String>) {
        self.problems.lock().expect("problems").extend(problems);
    }
}

struct Member {
    _directory: TempDir,
    workspace: Arc<Workspace>,
    watcher: Arc<Watcher>,
    session: Option<Session>,
    user: String,
}

impl Member {
    fn new(user: &str) -> Self {
        let directory = tempfile::tempdir().expect("tempdir");
        let workspace = Workspace::open_with_starter_data(
            directory.path().join(format!("Space of {user}")),
            Language::English,
            false,
        )
        .expect("open space");
        Self {
            _directory: directory,
            workspace,
            watcher: Arc::new(Watcher::default()),
            session: None,
            user: user.to_owned(),
        }
    }

    fn start(&mut self, server: &str) {
        let client_id = format!("client-{}", self.user);
        let config = SessionConfig {
            server: server.to_owned(),
            api: Api {
                server: server.to_owned(),
            },
            space_id: SPACE.to_owned(),
            client_id: client_id.clone(),
            user: Presence {
                client_id,
                user_id: self.user.clone(),
                name: self.user.clone(),
                color: "#3366ff".to_owned(),
                object_id: None,
                editing: false,
            },
        };
        self.session = Some(
            Session::start(
                self.workspace.clone(),
                config,
                Arc::new(Tokens(self.user.clone())),
                self.watcher.clone(),
            )
            .expect("start session"),
        );
    }

    fn synced(&self) -> bool {
        self.session
            .as_ref()
            .is_some_and(|session| session.status() == SyncStatus::Synced)
    }

    fn space_file(&self) -> Option<String> {
        fs::read_to_string(self.workspace.root().join("space.yaml")).ok()
    }

    fn files(&self) -> BTreeMap<String, String> {
        let root = self.workspace.root();
        let mut found = BTreeMap::new();
        collect(root, root, &mut found);
        found
    }
}

impl Drop for Member {
    fn drop(&mut self) {
        if let Some(session) = self.session.take() {
            session.stop();
        }
    }
}

fn collect(root: &Path, folder: &Path, found: &mut BTreeMap<String, String>) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for entry in entries.filter_map(Result::ok) {
        let path = entry.path();
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        if path.is_dir() {
            collect(root, &path, found);
        } else if let Ok(text) = fs::read_to_string(&path) {
            let relative = path
                .strip_prefix(root)
                .expect("inside")
                .components()
                .map(|part| part.as_os_str().to_string_lossy().into_owned())
                .collect::<Vec<_>>()
                .join("/");
            found.insert(relative, text);
        }
    }
}

fn wait_until(limit: Duration, mut condition: impl FnMut() -> bool) -> bool {
    let deadline = Instant::now() + limit;
    while Instant::now() < deadline {
        if condition() {
            return true;
        }
        thread::sleep(Duration::from_millis(20));
    }
    condition()
}

fn joined(server: &FakeServer) -> (Member, Member) {
    let mut ann = Member::new("ann");
    let mut bob = Member::new("bob");
    ann.start(&server.url());
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || ann.synced() && bob.synced()),
        "the members did not connect"
    );
    (ann, bob)
}

fn task_type(workspace: &Workspace) -> ObjectType {
    workspace
        .add_type(TypeDraft {
            name: "Tasks".to_owned(),
            singular: "Task".to_owned(),
            icon: Some("checklist".to_owned()),
            color: None,
            view: None,
            fields: vec![
                FieldDraft {
                    label: "Status".to_owned(),
                    kind: FieldKind::Choice,
                    choices: vec!["todo".into(), "done".into()],
                    default_choice: Some("todo".into()),
                },
                FieldDraft {
                    label: "Due".to_owned(),
                    kind: FieldKind::Date,
                    choices: Vec::new(),
                    default_choice: None,
                },
                FieldDraft {
                    label: "Urgent".to_owned(),
                    kind: FieldKind::Checkbox,
                    choices: Vec::new(),
                    default_choice: None,
                },
            ],
        })
        .expect("add type")
        .id
}

#[test]
fn a_custom_type_and_its_objects_reach_the_other_member() {
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let task = task_type(&ann.workspace);
    let mut draft = ObjectDraft::titled(task.clone(), "Plan the launch");
    draft
        .fields
        .insert("due".into(), FieldValue::Date("2026-12-31".into()));
    draft.fields.insert("urgent".into(), FieldValue::Bool(true));
    draft.body = "Steps to take.\n".to_owned();
    let created = ann.workspace.create_object(draft).expect("task");
    assert_eq!(created.path, "Tasks/Plan the launch.md");

    assert!(
        wait_until(CONVERGE, || bob.space_file() == ann.space_file()
            && bob.workspace.get_object(&created.id).is_ok()),
        "the description and the task did not arrive"
    );
    assert!(bob.workspace.space_description().has_type(&task));
    let received = bob.workspace.get_object(&created.id).expect("task");
    assert_eq!(received.path, created.path);
    assert_eq!(received.fields, created.fields);
    assert_eq!(
        fs::read_to_string(bob.workspace.absolute_path(&created.path)).expect("bob's file"),
        fs::read_to_string(ann.workspace.absolute_path(&created.path)).expect("ann's file")
    );

    let patch = ObjectPatch {
        fields: [
            ("status".to_owned(), Some(FieldValue::Text("done".into()))),
            ("urgent".to_owned(), Some(FieldValue::Bool(false))),
        ]
        .into_iter()
        .collect(),
        ..ObjectPatch::default()
    };
    bob.workspace
        .update_object(&created.id, patch, &received.revision)
        .expect("bob edits the task");
    assert!(
        wait_until(CONVERGE, || ann
            .workspace
            .get_object(&created.id)
            .is_ok_and(|detail| detail.fields.get("status")
                == Some(&FieldValue::Text("done".into()))
                && detail.fields.get("urgent")
                    == Some(&FieldValue::Bool(false)))),
        "bob's edit did not reach ann"
    );
    assert!(
        wait_until(CONVERGE, || ann.files() == bob.files()),
        "the spaces did not converge"
    );
    bob.workspace.trash_object(&created.id).expect("trash");
    assert!(
        wait_until(CONVERGE, || ann.workspace.get_object(&created.id).is_err()),
        "the trashed task stayed on ann's side"
    );
    assert!(ann.watcher.problems.lock().expect("problems").is_empty());
}

#[test]
fn the_space_description_syncs_as_whole_text_in_both_directions() {
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let task = task_type(&ann.workspace);
    assert!(
        wait_until(CONVERGE, || bob
            .workspace
            .space_description()
            .has_type(&task)),
        "bob did not get the new tab"
    );
    bob.workspace
        .update_type(
            &ObjectType::CONCEPT,
            TypePatch {
                hidden: Some(true),
                name: Some("Notions".to_owned()),
                ..TypePatch::default()
            },
        )
        .expect("bob hides concepts");
    assert!(
        wait_until(CONVERGE, || ann.space_file() == bob.space_file()
            && ann
                .workspace
                .type_definition(&ObjectType::CONCEPT)
                .is_some_and(|definition| definition.hidden)),
        "bob's change did not reach ann"
    );

    let person = ObjectType::new("person").expect("person");
    let mut description =
        SpaceDescription::parse(&ann.space_file().expect("ann's file")).expect("valid");
    description.types.push(TypeDefinition::custom(
        person.clone(),
        "People",
        "Person",
        "People",
    ));
    let rendered = description.render();
    fs::write(ann.workspace.root().join("space.yaml"), &rendered).expect("hand edit");
    ann.workspace.reload_space().expect("reload");
    assert!(
        wait_until(CONVERGE, || bob.space_file().as_deref()
            == Some(rendered.as_str())
            && bob.workspace.space_description().has_type(&person)),
        "the hand edit did not reach bob"
    );
    assert!(bob.workspace.root().join("People").is_dir());
}

struct Local {
    _directory: TempDir,
    workspace: Arc<Workspace>,
    recorder: Arc<Recorder>,
    bridge: Bridge,
}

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

impl Local {
    fn open() -> Self {
        let directory = tempfile::tempdir().expect("tempdir");
        let root = directory.path().join("Space");
        let workspace = Workspace::open(&root, Language::English).expect("open");
        let recorder = Arc::new(Recorder::default());
        workspace.subscribe(recorder.clone());
        let bridge =
            Bridge::new(workspace.clone(), SyncStore::open(&root).expect("store")).expect("bridge");
        Self {
            _directory: directory,
            workspace,
            recorder,
            bridge,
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

    fn receive(&mut self, updates: &[&LocalUpdate]) -> Vec<LocalUpdate> {
        let actor = SyncActor {
            name: "Teammate".to_owned(),
            session: "sync:teammate".to_owned(),
        };
        let mut produced = Vec::new();
        for update in updates {
            produced.extend(
                self.bridge
                    .apply_remote(&update.doc_id, &update.update, &actor)
                    .expect("apply remote"),
            );
        }
        produced.extend(self.pump());
        produced
    }
}

#[test]
fn an_object_that_arrives_before_its_type_is_written_once_the_type_is_known() {
    let mut ann = Local::open();
    let mut bob = Local::open();
    let mut seeded = ann.bridge.seed_from_files().expect("seed");
    seeded.extend(ann.pump());
    bob.receive(&seeded.iter().collect::<Vec<_>>());
    let task = task_type(&ann.workspace);
    let created = ann
        .workspace
        .create_object(ObjectDraft::titled(task.clone(), "Early bird"))
        .expect("task");
    let updates = ann.pump();
    let (space, objects): (Vec<&LocalUpdate>, Vec<&LocalUpdate>) = updates
        .iter()
        .partition(|update| update.doc_id == SPACE_DOC);
    assert!(!space.is_empty() && !objects.is_empty());

    let answer = bob.receive(&objects);
    assert!(answer.is_empty(), "{answer:?}");
    assert!(bob.workspace.get_object(&created.id).is_err());
    assert!(!bob.workspace.root().join("Tasks").exists());
    assert!(!bob.workspace.root().join("space.yaml").exists());

    bob.receive(&space);
    assert!(bob.workspace.space_description().has_type(&task));
    let received = bob.workspace.get_object(&created.id).expect("task arrived");
    assert_eq!(received.path, "Tasks/Early bird.md");
    assert_eq!(
        fs::read_to_string(bob.workspace.absolute_path(&received.path)).expect("bob"),
        fs::read_to_string(ann.workspace.absolute_path(&created.path)).expect("ann")
    );
    assert_eq!(
        fs::read_to_string(bob.workspace.root().join("space.yaml")).expect("bob"),
        fs::read_to_string(ann.workspace.root().join("space.yaml")).expect("ann")
    );
}

#[test]
fn a_local_edit_waiting_to_be_sent_wins_over_a_remote_description() {
    let mut ann = Local::open();
    let mut bob = Local::open();
    let mut seeded = ann.bridge.seed_from_files().expect("seed");
    seeded.extend(ann.pump());
    bob.receive(&seeded.iter().collect::<Vec<_>>());
    let task = task_type(&ann.workspace);
    let from_ann = ann.pump();

    let local = "version: 1\ntypes:\n- id: idea\n";
    fs::write(bob.workspace.root().join("space.yaml"), local).expect("bob edits by hand");
    let answer = bob.receive(&from_ann.iter().collect::<Vec<_>>());
    assert_eq!(
        fs::read_to_string(bob.workspace.root().join("space.yaml")).expect("kept"),
        local
    );
    assert!(
        answer.iter().any(|update| update.doc_id == SPACE_DOC),
        "bob's own text must be sent"
    );
    ann.receive(&answer.iter().collect::<Vec<_>>());
    assert_eq!(
        fs::read_to_string(ann.workspace.root().join("space.yaml")).expect("ann"),
        local
    );
    assert!(!ann.workspace.space_description().has_type(&task));
}

#[test]
fn clients_that_only_know_the_research_folders_skip_custom_entries() {
    assert_eq!(classify("Tasks/Plan.md"), None);
    assert_eq!(classify("space.yaml"), None);
    assert_eq!(
        classify("Ideas/Plan.md"),
        Some(VaultFileKind::Object(ObjectType::IDEA))
    );

    let space = new_doc();
    {
        let mut txn = space.transact_mut();
        set_space_name(&mut txn, &space, "Team");
        set_space_file(&mut txn, &space, Some("types:\n- id: idea\n"));
        set_object_entry(
            &mut txn,
            &space,
            "0b0f3a52-5a43-4a43-9d0c-6f1f8f1d2a11",
            &SpaceEntry {
                path: "Tasks/Plan.md".to_owned(),
                kind: "task".to_owned(),
                trashed: false,
            },
        );
    }
    assert_eq!(space_name(&space).as_deref(), Some("Team"));
    assert_eq!(space_file(&space).as_deref(), Some("types:\n- id: idea\n"));
    let entries = object_entries(&space);
    assert_eq!(entries.len(), 1);
    assert_eq!(classify(&entries[0].1.path), None);
    {
        let mut txn = space.transact_mut();
        set_space_file(&mut txn, &space, None);
    }
    assert_eq!(space_file(&space), None);
    assert_eq!(space_name(&space).as_deref(), Some("Team"));
    assert_eq!(SPACE_DOC, "space");
}

#[test]
fn fields_older_clients_do_not_know_travel_as_plain_keys() {
    let yaml = "types:\n- id: paper\n  fields:\n  - name: rating\n    kind: number\n  - name: read_on\n    kind: date\n";
    let description = SpaceDescription::parse(yaml).expect("valid");
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Space");
    fs::create_dir_all(&root).expect("root");
    fs::write(root.join("space.yaml"), yaml).expect("space.yaml");
    let workspace = Workspace::open(&root, Language::English).expect("open");
    let mut draft = ObjectDraft::titled(ObjectType::PAPER, "Rated");
    draft
        .fields
        .insert("rating".into(), FieldValue::Number(4.5));
    draft
        .fields
        .insert("read_on".into(), FieldValue::Date("2026-01-02".into()));
    draft
        .fields
        .insert("year".into(), FieldValue::Integer(2020));
    let created = workspace.create_object(draft).expect("paper");
    let (_, document) = workspace
        .object_document(&created.id)
        .expect("read")
        .expect("present");

    let doc = new_doc();
    {
        let mut txn = doc.transact_mut();
        write_object(&mut txn, &doc, &document);
    }
    let as_old_client_reads_it = read_object(&doc).expect("old read");
    assert_eq!(
        as_old_client_reads_it.fields.keys().collect::<Vec<_>>(),
        vec!["stance", "status", "year"]
    );
    let old_text = render_object(&as_old_client_reads_it).expect("old render");
    assert!(old_text.contains("rating: 4.5\n"), "{old_text}");
    assert!(old_text.contains("read_on: 2026-01-02\n"), "{old_text}");

    let as_new_client_reads_it = read_object_in(&description, &doc).expect("new read");
    assert_eq!(as_new_client_reads_it.fields, document.fields);
    assert_eq!(
        as_new_client_reads_it.fields["rating"],
        FieldValue::Number(4.5)
    );
}
