#![cfg(unix)]

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use plec_core::{Language, ObjectDraft, ObjectPatch, ObjectType, PlecError, Workspace};
use plec_sync::SyncError;
use plec_sync::api::Api;
use plec_sync::fake_server::{self, FakeServer};
use plec_sync::session::{
    Presence, Session, SessionConfig, SessionObserver, SyncStatus, TokenProvider,
};
use plec_sync::store::SyncStore;
use tempfile::TempDir;
use yrs::updates::decoder::Decode;
use yrs::{Text, Transact, WriteTxn};

const SPACE: &str = "5b0c8c8e-1111-4a43-9d0c-6f1f8f1d2a11";
const CONVERGE: Duration = Duration::from_secs(5);
const RECOVER: Duration = Duration::from_secs(15);
const JOIN: Duration = Duration::from_secs(15);
const PARALLEL_TESTS: usize = 3;

static RUNNING: Mutex<usize> = Mutex::new(0);
static FREED: Condvar = Condvar::new();

struct Slot;

impl Slot {
    fn take() -> Self {
        let mut running = RUNNING.lock().unwrap_or_else(PoisonError::into_inner);
        while *running >= PARALLEL_TESTS {
            running = FREED.wait(running).unwrap_or_else(PoisonError::into_inner);
        }
        *running += 1;
        Slot
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        *RUNNING.lock().unwrap_or_else(PoisonError::into_inner) -= 1;
        FREED.notify_one();
    }
}

#[derive(Default)]
struct Tokens {
    user: String,
    refreshes: AtomicUsize,
    access_failures: AtomicUsize,
    refresh_failures: Mutex<Vec<SyncError>>,
    refresh_delay: Mutex<Duration>,
    refreshing: AtomicBool,
    overlapping: AtomicUsize,
}

impl TokenProvider for Tokens {
    fn access_token(&self) -> Result<String, SyncError> {
        let mut failures = self.access_failures.load(Ordering::SeqCst);
        while failures > 0 {
            match self.access_failures.compare_exchange(
                failures,
                failures - 1,
                Ordering::SeqCst,
                Ordering::SeqCst,
            ) {
                Ok(_) => return Err(SyncError::Network("offline".to_owned())),
                Err(current) => failures = current,
            }
        }
        Ok(format!(
            "token-{}-{}",
            self.user,
            self.refreshes.load(Ordering::SeqCst)
        ))
    }

    fn refresh(&self) -> Result<String, SyncError> {
        if self.refreshing.swap(true, Ordering::SeqCst) {
            self.overlapping.fetch_add(1, Ordering::SeqCst);
            thread::sleep(*self.refresh_delay.lock().expect("delay"));
            return Err(SyncError::Unauthorized);
        }
        thread::sleep(*self.refresh_delay.lock().expect("delay"));
        let failure = self.refresh_failures.lock().expect("failures").pop();
        let result = match failure {
            Some(error) => Err(error),
            None => {
                let count = self.refreshes.fetch_add(1, Ordering::SeqCst) + 1;
                Ok(format!("token-{}-{count}", self.user))
            }
        };
        self.refreshing.store(false, Ordering::SeqCst);
        result
    }
}

#[derive(Default)]
struct Watcher {
    statuses: Mutex<Vec<SyncStatus>>,
    presence: Mutex<Vec<Presence>>,
    remote: Mutex<Vec<String>>,
    problems: Mutex<Vec<String>>,
}

impl SessionObserver for Watcher {
    fn status_changed(&self, status: SyncStatus) {
        self.statuses.lock().expect("statuses").push(status);
    }

    fn presence_changed(&self, members: Vec<Presence>) {
        *self.presence.lock().expect("presence") = members;
    }

    fn remote_objects_changed(&self, object_ids: Vec<String>) {
        self.remote.lock().expect("remote").extend(object_ids);
    }

    fn problems_reported(&self, problems: Vec<String>) {
        self.problems.lock().expect("problems").extend(problems);
    }
}

struct Member {
    _directory: TempDir,
    workspace: Arc<Workspace>,
    watcher: Arc<Watcher>,
    tokens: Arc<Tokens>,
    session: Option<Session>,
    user: String,
    client_id: String,
}

impl Member {
    fn new(seeded: bool, user: &str, client_id: &str) -> Self {
        let directory = tempfile::tempdir().expect("tempdir");
        let workspace = Workspace::open_with_starter_data(
            directory.path().join(format!("Space of {user}")),
            Language::English,
            seeded,
        )
        .expect("open space");
        Self {
            _directory: directory,
            workspace,
            watcher: Arc::new(Watcher::default()),
            tokens: Arc::new(Tokens {
                user: user.to_owned(),
                ..Tokens::default()
            }),
            session: None,
            user: user.to_owned(),
            client_id: client_id.to_owned(),
        }
    }

    fn start(&mut self, server: &str) {
        let config = SessionConfig {
            server: server.to_owned(),
            api: Api {
                server: server.to_owned(),
            },
            space_id: SPACE.to_owned(),
            client_id: self.client_id.clone(),
            user: Presence {
                client_id: self.client_id.clone(),
                user_id: self.user.clone(),
                name: capitalized(&self.user),
                color: "#3366ff".to_owned(),
                object_id: None,
                editing: false,
            },
        };
        let session = Session::start(
            self.workspace.clone(),
            config,
            self.tokens.clone(),
            self.watcher.clone(),
        )
        .expect("start session");
        self.session = Some(session);
    }

    fn stop(&mut self) {
        if let Some(session) = self.session.take() {
            session.stop();
        }
    }

    fn session(&self) -> &Session {
        self.session.as_ref().expect("running session")
    }

    fn files(&self) -> BTreeMap<String, String> {
        let root = self.workspace.root();
        let mut found = BTreeMap::new();
        for folder in ["Papers", "Concepts", "Ideas", "Directions", "Boards"] {
            collect(root, &root.join(folder), &mut found);
        }
        found
    }

    fn body(&self, id: &str) -> Option<String> {
        self.workspace.get_object(id).ok().map(|detail| detail.body)
    }

    fn edit_body(&self, id: &str, edit: impl Fn(&str) -> String) {
        for _ in 0..50 {
            let detail = self.workspace.get_object(id).expect("object");
            let patch = ObjectPatch {
                body: Some(edit(&detail.body)),
                ..ObjectPatch::default()
            };
            match self.workspace.update_object(id, patch, &detail.revision) {
                Ok(_) => return,
                Err(PlecError::RevisionConflict { .. }) => thread::sleep(Duration::from_millis(10)),
                Err(error) => panic!("edit failed: {error}"),
            }
        }
        panic!("the object kept changing");
    }

    fn create(&self, title: &str, body: &str) -> String {
        let mut draft = ObjectDraft::titled(ObjectType::IDEA, title);
        draft.body = body.to_owned();
        self.workspace.create_object(draft).expect("create").id
    }

    fn presence(&self) -> Vec<Presence> {
        self.watcher.presence.lock().expect("presence").clone()
    }

    fn last_status(&self) -> Option<SyncStatus> {
        self.watcher
            .statuses
            .lock()
            .expect("statuses")
            .last()
            .cloned()
    }
}

impl Drop for Member {
    fn drop(&mut self) {
        self.stop();
    }
}

fn capitalized(text: &str) -> String {
    let mut characters = text.chars();
    characters
        .next()
        .map(|first| first.to_uppercase().chain(characters).collect())
        .unwrap_or_default()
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

fn pending_count(member: &Member) -> usize {
    SyncStore::open(member.workspace.root())
        .expect("store")
        .pending()
        .expect("pending")
        .len()
}

fn cursor(member: &Member) -> u64 {
    SyncStore::open(member.workspace.root())
        .expect("store")
        .last_seq()
        .expect("cursor")
}

fn settled(server: &FakeServer, member: &Member) {
    let mut pushes = server.pushes();
    let mut quiet_since = Instant::now();
    let quiet = wait_until(RECOVER, || {
        let now = server.pushes();
        if now != pushes {
            pushes = now;
            quiet_since = Instant::now();
        }
        member.session().status() == SyncStatus::Synced
            && pending_count(member) == 0
            && quiet_since.elapsed() >= Duration::from_millis(300)
    });
    assert!(quiet, "{} did not settle", member.user);
}

fn joined(server: &FakeServer) -> (Member, Member) {
    let mut ann = Member::new(true, "ann", "client-ann");
    let mut bob = Member::new(false, "bob", "client-bob");
    ann.start(&server.url());
    bob.start(&server.url());
    assert!(
        wait_until(JOIN, || bob.files().len() == 10
            && bob.files() == ann.files()),
        "bob did not receive the shared space"
    );
    assert!(wait_until(JOIN, || {
        ann.session().status() == SyncStatus::Synced && bob.session().status() == SyncStatus::Synced
    }));
    (ann, bob)
}

fn shared_note(ann: &Member, bob: &Member) -> String {
    let id = ann.create(
        "Shared idea",
        "Ann's paragraph.\n\nMiddle paragraph.\n\nBob's paragraph.\n",
    );
    assert!(
        wait_until(CONVERGE, || bob.body(&id).is_some()),
        "the new note did not arrive"
    );
    id
}

#[test]
fn two_spaces_converge_after_edits_on_both_sides() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    ann.edit_body(&id, |body| {
        body.replace("Ann's paragraph.", "Ann's paragraph, edited.")
    });
    bob.edit_body(&id, |body| {
        body.replace("Bob's paragraph.", "Bob's paragraph, edited.")
    });
    let other = bob.create("Bob's own idea", "Created on the second device.\n");
    assert!(
        wait_until(CONVERGE, || {
            let files = ann.files();
            files == bob.files()
                && ann.body(&id).is_some_and(|body| {
                    body.contains("Ann's paragraph, edited.")
                        && body.contains("Bob's paragraph, edited.")
                })
                && ann.body(&other).is_some()
        }),
        "the spaces did not converge"
    );
    assert!(ann.watcher.remote.lock().expect("remote").contains(&other));
    assert!(bob.watcher.remote.lock().expect("remote").contains(&id));
    let activity = ann.workspace.list_activity(50).expect("activity");
    assert!(activity.iter().any(|entry| entry.actor == "Bob"));
}

#[test]
fn changes_made_while_the_server_is_down_arrive_after_it_returns() {
    let _slot = Slot::take();
    let mut server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    let port = server.port;
    let state = server.state();
    server.stop();
    assert!(wait_until(RECOVER, || ann.session().status() == SyncStatus::Offline));
    ann.edit_body(&id, |body| format!("{body}Written while offline.\n"));
    assert!(
        wait_until(CONVERGE, || pending_count(&ann) > 0),
        "the offline change was not kept in the pending log"
    );
    assert!(matches!(
        ann.session().status(),
        SyncStatus::Offline | SyncStatus::Connecting
    ));
    let _server = FakeServer::start_on(port, state);
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Written while offline."))),
        "the offline change did not arrive"
    );
    assert!(wait_until(RECOVER, || ann.session().status() == SyncStatus::Synced));
    assert!(wait_until(RECOVER, || pending_count(&ann) == 0));
}

#[test]
fn a_reconnecting_member_receives_only_newer_updates() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, mut bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    assert!(wait_until(CONVERGE, || bob.files() == ann.files()));
    bob.stop();
    let last_seq = cursor(&bob);
    assert!(last_seq > 0);
    for round in 0..3 {
        ann.edit_body(&id, |body| format!("{body}Round {round}.\n"));
    }
    settled(&server, &ann);
    let head = server.head_seq(SPACE);
    assert!(head > last_seq);
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Round 2."))),
        "bob did not catch up"
    );
    let hello = server
        .hellos("client-bob")
        .last()
        .cloned()
        .expect("bob said hello again");
    assert_eq!(hello.last_seq, last_seq);
    assert_eq!(hello.streamed, head - last_seq);
    assert!((hello.streamed as usize) < server.stored_count(SPACE));
    assert!(server.state_requests("client-bob").is_empty());
}

#[test]
fn a_member_behind_compaction_catches_up_with_state_requests() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, mut bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    bob.stop();
    ann.edit_body(&id, |body| format!("{body}After compaction.\n"));
    let other = ann.create("Made while Bob was away", "Hello Bob.\n");
    settled(&server, &ann);
    let head = server.head_seq(SPACE);
    assert!(head > cursor(&bob));
    server.set_compacted_before(SPACE, head);
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || {
            bob.body(&id)
                .is_some_and(|body| body.contains("After compaction."))
                && bob.body(&other).is_some()
                && bob.files() == ann.files()
        }),
        "bob did not catch up through state requests"
    );
    let requests = server.state_requests("client-bob");
    assert_eq!(requests.first().map(String::as_str), Some("space"));
    assert!(requests.contains(&format!("o:{id}")));
    assert!(requests.contains(&format!("o:{other}")));
    assert_eq!(
        server.hellos("client-bob").last().expect("hello").streamed,
        0
    );
    assert!(wait_until(CONVERGE, || cursor(&bob) >= head));
}

#[test]
fn a_cursor_above_the_server_head_falls_back_to_state_requests() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, mut bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    bob.stop();
    SyncStore::open(bob.workspace.root())
        .expect("store")
        .set_last_seq(1_000_000)
        .expect("restored database");
    ann.edit_body(&id, |body| format!("{body}Seen after the restore.\n"));
    settled(&server, &ann);
    let head = server.head_seq(SPACE);
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Seen after the restore."))),
        "bob did not recover from the restored server"
    );
    assert_eq!(
        server
            .state_requests("client-bob")
            .first()
            .map(String::as_str),
        Some("space")
    );
    assert!(wait_until(CONVERGE, || {
        let seq = cursor(&bob);
        seq >= head && seq < 1_000_000
    }));
}

#[test]
fn own_updates_in_the_backlog_move_the_cursor_without_counting_as_remote() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (mut ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    ann.edit_body(&id, |body| format!("{body}Ann's own line.\n"));
    settled(&server, &ann);
    let files = ann.files();
    ann.stop();
    SyncStore::open(ann.workspace.root())
        .expect("store")
        .set_last_seq(0)
        .expect("forget the cursor");
    ann.watcher.remote.lock().expect("remote").clear();
    let head = server.head_seq(SPACE);
    ann.start(&server.url());
    assert!(
        wait_until(CONVERGE, || cursor(&ann) >= head),
        "the cursor did not move past ann's own updates"
    );
    assert_eq!(
        server.hellos("client-ann").last().expect("hello").last_seq,
        0
    );
    assert!(ann.watcher.remote.lock().expect("remote").is_empty());
    assert_eq!(ann.files(), files);
}

#[test]
fn updates_without_an_author_are_recorded_for_the_team() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    server.hide_authors(true);
    bob.edit_body(&id, |body| format!("{body}Compacted line.\n"));
    assert!(wait_until(CONVERGE, || ann
        .body(&id)
        .is_some_and(|body| body.contains("Compacted line."))));
    let latest = ann.workspace.list_activity(1).expect("activity");
    assert_eq!(latest[0].actor, "Team");
    assert_eq!(latest[0].session, "sync:team");
}

#[test]
fn rate_limited_pushes_stay_pending_and_are_sent_again() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    server.rate_limit_next_pushes(2);
    ann.edit_body(&id, |body| format!("{body}Sent after a rate limit.\n"));
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Sent after a rate limit."))),
        "the rate limited change never arrived"
    );
    settled(&server, &ann);
    assert_eq!(server.hellos("client-ann").len(), 1);
}

#[test]
fn a_member_removed_from_the_team_stops_syncing() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    server.reject_members(true);
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || bob.session().status()
            == SyncStatus::Error(
                "This space is no longer shared with you".to_owned()
            )),
        "the session did not stop"
    );
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 0);
}

#[test]
fn presence_shows_both_members_and_what_they_view() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    assert!(
        wait_until(CONVERGE, || ann.presence().len() == 2
            && bob.presence().len() == 2),
        "presence did not show both members"
    );
    let names: Vec<String> = ann
        .presence()
        .into_iter()
        .map(|member| member.name)
        .collect();
    assert_eq!(names, vec!["Ann".to_owned(), "Bob".to_owned()]);
    bob.session().set_viewing(Some(id.clone()));
    assert!(
        wait_until(CONVERGE, || ann.presence().iter().any(|member| {
            member.user_id == "bob" && member.object_id.as_deref() == Some(id.as_str())
        })),
        "ann did not see what bob is viewing"
    );
    assert!(bob.presence().iter().any(|member| {
        member.client_id == "client-bob" && member.object_id.as_deref() == Some(id.as_str())
    }));
    assert!(ann.presence().iter().all(|member| !member.editing));
    bob.session().set_editing(true);
    assert!(
        wait_until(CONVERGE, || ann.presence().iter().any(|member| {
            member.user_id == "bob"
                && member.editing
                && member.object_id.as_deref() == Some(id.as_str())
        })),
        "ann did not see that bob is editing"
    );
    let board = "board:Boards/Plan.canvas".to_owned();
    bob.session().set_viewing(Some(board.clone()));
    assert!(
        wait_until(CONVERGE, || ann.presence().iter().any(|member| {
            member.user_id == "bob"
                && !member.editing
                && member.object_id.as_deref() == Some(board.as_str())
        })),
        "moving to a board did not end editing the note"
    );
    drop(bob);
    assert!(
        wait_until(CONVERGE, || ann.presence().len() == 1),
        "bob did not leave"
    );
}

#[test]
fn a_rejected_token_is_refreshed_once_and_then_reported() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    server.reject_tokens(true);
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.start(&server.url());
    assert!(
        wait_until(CONVERGE, || matches!(
            bob.session().status(),
            SyncStatus::Error(_)
        )),
        "the session did not report the rejected token"
    );
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 1);
    assert_eq!(
        bob.session().status(),
        SyncStatus::Error("Sign in again".to_owned())
    );
    assert_eq!(
        bob.last_status(),
        Some(SyncStatus::Error("Sign in again".to_owned()))
    );
    thread::sleep(Duration::from_millis(600));
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 1);
    assert!(server.hellos("client-bob").is_empty());
}

#[test]
fn a_connection_closed_by_the_server_reconnects_without_losing_changes() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    let hellos_before = server.hellos("client-ann").len();
    server.close_connections();
    ann.edit_body(&id, |body| format!("{body}Typed during the reconnect.\n"));
    bob.edit_body(&id, |body| {
        body.replace("Middle paragraph.", "Middle paragraph by Bob.")
    });
    assert!(
        wait_until(RECOVER, || {
            ann.body(&id) == bob.body(&id)
                && ann.body(&id).is_some_and(|body| {
                    body.contains("Typed during the reconnect.")
                        && body.contains("Middle paragraph by Bob.")
                })
        }),
        "a change was lost across the reconnect"
    );
    assert!(server.hellos("client-ann").len() > hellos_before);
    assert!(server.pushes() > 0);
    assert!(wait_until(RECOVER, || ann.files() == bob.files()));
}

#[test]
fn an_attachment_added_on_one_side_appears_on_the_other() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let content: Vec<u8> = b"%PDF-1.7\n"
        .iter()
        .copied()
        .chain((0..200_000u32).map(|index| (index % 253) as u8))
        .collect();
    let relative = ann
        .workspace
        .save_attachment("Attention is all you need.pdf", &content)
        .expect("save attachment");
    let target = bob.workspace.absolute_path(&relative);
    assert!(
        wait_until(RECOVER, || fs::read(&target)
            .is_ok_and(|bytes| bytes == content)),
        "the attachment did not arrive"
    );
    assert_eq!(server.uploads(), 1);
    thread::sleep(Duration::from_millis(3_500));
    assert_eq!(server.uploads(), 1);
    let leftovers: Vec<String> = fs::read_dir(target.parent().expect("folder"))
        .expect("attachments")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with('.'))
        .collect();
    assert!(leftovers.is_empty(), "{leftovers:?}");
}

#[test]
fn objects_whose_ids_are_not_uuids_sync_without_blocking_others() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let relative = "Ideas/Zettel.md";
    fs::write(
        ann.workspace.absolute_path(relative),
        "---\nid: 202312101530\ntype: idea\ntitle: Zettel\n---\nImported from a slip box.\n",
    )
    .expect("imported note");
    ann.workspace.refresh().expect("refresh");
    assert!(
        wait_until(CONVERGE, || bob.body("202312101530").as_deref()
            == Some("Imported from a slip box.\n")),
        "the imported note did not arrive"
    );
    let other = ann.create("After the import", "Still syncing.\n");
    assert!(
        wait_until(CONVERGE, || bob.body(&other).is_some()),
        "a later change did not arrive"
    );
    bob.edit_body("202312101530", |body| format!("{body}Edited by Bob.\n"));
    assert!(
        wait_until(CONVERGE, || ann
            .body("202312101530")
            .is_some_and(|body| body.contains("Edited by Bob."))),
        "an edit of the imported note did not come back"
    );
    settled(&server, &ann);
    assert!(wait_until(CONVERGE, || ann.files() == bob.files()));
    assert!(
        server
            .stored_doc_ids(SPACE)
            .iter()
            .filter_map(|doc_id| doc_id.strip_prefix("o:"))
            .all(fake_server::is_uuid)
    );
}

#[test]
fn a_note_larger_than_one_frame_is_split_and_arrives_whole() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let large: String = (0..60_000)
        .map(|index| format!("Line {index} 😀 текст\n"))
        .collect();
    assert!(large.len() > 3 * 1024 * 1024 / 2);
    let id = ann.create("Large transcript", &large);
    let other = ann.create("Written after the large note", "Small.\n");
    assert!(
        wait_until(RECOVER, || bob.body(&id).as_deref() == Some(large.as_str())
            && bob.body(&other).is_some()),
        "the large note did not arrive whole"
    );
    settled(&server, &ann);
    assert_eq!(server.hellos("client-ann").len(), 1);
    assert!(wait_until(CONVERGE, || ann.files() == bob.files()));
}

#[test]
fn an_oversized_entry_left_in_the_pending_log_is_split_on_start() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (mut ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &ann);
    ann.stop();
    let large: String = (0..80_000)
        .map(|index| format!("Kept line {index} 🎉\n"))
        .collect();
    let store = SyncStore::open(ann.workspace.root()).expect("store");
    let doc_id = plec_sync::doc::object_doc_id(&id);
    let doc = plec_sync::doc::new_doc();
    {
        let state = store.load_doc(&doc_id).expect("load").expect("saved");
        let update = yrs::Update::decode_v1(&state).expect("decode");
        doc.transact_mut().apply_update(update).expect("apply");
    }
    let update = {
        let mut txn = doc.transact_mut();
        let body = txn.get_or_insert_text("body");
        let end = body.len(&txn);
        body.insert(&mut txn, end, &large);
        txn.encode_update_v1()
    };
    assert!(update.len() > 1024 * 1024);
    store
        .append_pending(1_000, &doc_id, &update)
        .expect("old entry");
    ann.edit_body(&id, |body| format!("{body}{large}"));
    ann.start(&server.url());
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.ends_with(&large))),
        "the oversized pending entry did not arrive"
    );
    settled(&server, &ann);
    assert!(
        store
            .pending()
            .expect("pending")
            .iter()
            .all(|(request_id, _, _)| *request_id != 1_000)
    );
}

fn quarantined_ids(member: &Member) -> Vec<u64> {
    SyncStore::open(member.workspace.root())
        .expect("store")
        .quarantined()
        .expect("quarantine")
        .into_iter()
        .map(|(request_id, _, _)| request_id)
        .collect()
}

#[test]
fn changes_the_server_keeps_rejecting_are_set_aside_and_the_rest_syncs() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (mut ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &ann);
    ann.stop();
    let doc_id = plec_sync::doc::object_doc_id(&id);
    let store = SyncStore::open(ann.workspace.root()).expect("store");
    store
        .append_pending(5_000, &doc_id, b"not an update")
        .expect("invalid entry");
    store
        .append_pending(5_001, &doc_id, &vec![9u8; 100 * 1024])
        .expect("large entry");
    store
        .append_pending(5_002, &doc_id, &vec![8u8; 2 * 1024 * 1024])
        .expect("entry over the frame limit");
    server.set_largest_update(64 * 1024);
    ann.start(&server.url());
    ann.edit_body(&id, |body| format!("{body}Sent after the rejected ones.\n"));
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Sent after the rejected ones."))),
        "the rejected changes blocked the queue"
    );
    settled(&server, &ann);
    let mut quarantined = quarantined_ids(&ann);
    quarantined.sort_unstable();
    assert_eq!(quarantined, vec![5_000, 5_001, 5_002]);
    assert_eq!(server.rejected_updates(), 2);
    let problems = ann.watcher.problems.lock().expect("problems").clone();
    assert_eq!(problems.len(), 3, "{problems:?}");
    assert!(problems.iter().all(|problem| problem.contains(&doc_id)));
}

#[test]
fn a_change_that_makes_the_server_close_is_set_aside_after_it_is_sent_alone() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (mut ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &ann);
    ann.stop();
    let poison = "b:Boards/Poison";
    server.close_on_push_to(poison);
    let update = {
        let doc = plec_sync::doc::new_doc();
        let mut txn = doc.transact_mut();
        let text = txn.get_or_insert_text("body");
        text.insert(&mut txn, 0, "poison");
        txn.encode_update_v1()
    };
    SyncStore::open(ann.workspace.root())
        .expect("store")
        .append_pending(7_000, poison, &update)
        .expect("poison entry");
    ann.start(&server.url());
    ann.edit_body(&id, |body| format!("{body}After the poison.\n"));
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("After the poison."))),
        "the change that closes the connection blocked the queue"
    );
    settled(&server, &ann);
    assert_eq!(quarantined_ids(&ann), vec![7_000]);
    assert_eq!(server.poison_closes(), 2);
    assert_eq!(ann.watcher.problems.lock().expect("problems").len(), 1);
}

#[test]
fn a_repaired_full_state_with_seq_zero_is_applied_without_moving_the_cursor() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, mut bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &bob);
    bob.stop();
    let before = cursor(&bob);
    ann.edit_body(&id, |body| format!("{body}Only in the snapshot.\n"));
    settled(&server, &ann);
    server.compact_quietly(SPACE, &plec_sync::doc::object_doc_id(&id));
    assert!(server.head_seq(SPACE) > before);
    bob.start(&server.url());
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Only in the snapshot."))),
        "the repaired state was not applied"
    );
    assert!(
        wait_until(RECOVER, || bob.session().status() == SyncStatus::Synced),
        "bob never finished catching up"
    );
    thread::sleep(Duration::from_millis(700));
    assert_eq!(cursor(&bob), before);
    assert!(bob.watcher.problems.lock().expect("problems").is_empty());
}

#[test]
fn a_live_gap_fill_with_several_updates_is_applied_in_order() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    server.hold_live_to("client-bob");
    for round in 0..3 {
        ann.edit_body(&id, |body| format!("{body}Gap line {round}.\n"));
        assert!(wait_until(CONVERGE, || server.held_count("client-bob") > round));
    }
    settled(&server, &ann);
    let head = server.head_seq(SPACE);
    assert!(
        !bob.body(&id)
            .is_some_and(|body| body.contains("Gap line 0."))
    );
    server.release_live_to("client-bob");
    assert!(
        wait_until(CONVERGE, || bob.body(&id) == ann.body(&id)),
        "the gap fill was not applied"
    );
    assert!(wait_until(CONVERGE, || cursor(&bob) == head));
    assert_eq!(server.hellos("client-bob").len(), 1);
}

#[test]
fn an_acknowledged_push_never_moves_the_cursor_past_a_missing_update() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    let other = ann.create("Bob writes here", "Start.\n");
    assert!(wait_until(CONVERGE, || bob.body(&other).is_some()));
    settled(&server, &bob);
    server.hold_live_to("client-bob");
    ann.edit_body(&id, |body| format!("{body}Lost publish.\n"));
    assert!(wait_until(CONVERGE, || server.held_count("client-bob") > 0));
    let missing = server.head_seq(SPACE);
    bob.edit_body(&other, |body| format!("{body}Bob's line.\n"));
    assert!(wait_until(CONVERGE, || server.head_seq(SPACE) > missing));
    settled(&server, &bob);
    thread::sleep(Duration::from_millis(700));
    assert!(cursor(&bob) < missing);
    server.fail_gap_read_for("client-bob");
    server.close_connections();
    assert!(
        wait_until(RECOVER, || bob
            .body(&id)
            .is_some_and(|body| body.contains("Lost publish."))),
        "the update that was never delivered live was skipped"
    );
    assert!(
        server
            .hellos("client-bob")
            .last()
            .is_some_and(|hello| hello.last_seq < missing)
    );
}

#[test]
fn a_failed_gap_read_reconnects_from_the_saved_cursor_and_keeps_pending_changes() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &bob);
    let hellos = server.hellos("client-bob").len();
    server.hold_live_to("client-bob");
    ann.edit_body(&id, |body| {
        body.replace("Ann's paragraph.", "Ann's paragraph, held.")
    });
    assert!(wait_until(CONVERGE, || server.held_count("client-bob") > 0));
    server.rate_limit_next_pushes(1);
    bob.edit_body(&id, |body| {
        body.replace("Bob's paragraph.", "Bob's paragraph, pending.")
    });
    assert!(wait_until(CONVERGE, || pending_count(&bob) > 0));
    server.fail_gap_read_for("client-bob");
    assert!(
        wait_until(RECOVER, || {
            let (Some(first), Some(second)) = (ann.body(&id), bob.body(&id)) else {
                return false;
            };
            first == second
                && first.contains("Ann's paragraph, held.")
                && first.contains("Bob's paragraph, pending.")
        }),
        "a change was lost after the failed gap read"
    );
    assert!(server.hellos("client-bob").len() > hellos);
    assert!(bob.watcher.problems.lock().expect("problems").is_empty());
    assert!(quarantined_ids(&bob).is_empty());
    settled(&server, &bob);
}

#[cfg(unix)]
fn set_writable(folder: &Path, writable: bool) {
    use std::os::unix::fs::PermissionsExt;
    let mode = if writable { 0o755 } else { 0o555 };
    fs::set_permissions(folder, fs::Permissions::from_mode(mode)).expect("permissions");
}

#[cfg(unix)]
#[test]
fn the_cursor_waits_while_documents_cannot_be_saved() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &bob);
    thread::sleep(Duration::from_millis(700));
    let before = cursor(&bob);
    let docs = bob.workspace.root().join(".plec/sync/docs");
    set_writable(&docs, false);
    ann.edit_body(&id, |body| {
        format!("{body}Arrives while the disk is full.\n")
    });
    settled(&server, &ann);
    thread::sleep(Duration::from_millis(1_500));
    let held = cursor(&bob);
    let written = bob
        .body(&id)
        .is_some_and(|body| body.contains("Arrives while the disk is full."));
    set_writable(&docs, true);
    assert_eq!(held, before, "the cursor moved past an unsaved update");
    assert!(!written, "the file got ahead of its unsaved document");
    let head = server.head_seq(SPACE);
    assert!(
        wait_until(CONVERGE, || bob.body(&id).is_some_and(
            |body| body.contains("Arrives while the disk is full.")
        )),
        "the update was not written once the disk recovered"
    );
    assert!(wait_until(CONVERGE, || cursor(&bob) >= head));
    let store = SyncStore::open(bob.workspace.root()).expect("store");
    let state = store
        .load_doc(&plec_sync::doc::object_doc_id(&id))
        .expect("load")
        .expect("saved");
    let doc = plec_sync::doc::new_doc();
    doc.transact_mut()
        .apply_update(yrs::Update::decode_v1(&state).expect("decode"))
        .expect("apply");
    assert!(
        plec_sync::doc::read_object(&doc)
            .is_some_and(|object| object.body.contains("Arrives while the disk is full."))
    );
}

fn damage_documents(member: &Member, damage: impl Fn(&Path, usize)) {
    let folder = member.workspace.root().join(".plec/sync/docs");
    let mut files: Vec<_> = fs::read_dir(&folder)
        .expect("docs")
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|extension| extension == "bin"))
        .collect();
    files.sort();
    for (index, path) in files.iter().enumerate() {
        damage(path, index);
    }
}

fn lost_documents_case(damage: impl Fn(&Path, usize)) {
    let server = FakeServer::start();
    let (ann, mut bob) = joined(&server);
    let id = shared_note(&ann, &bob);
    settled(&server, &ann);
    settled(&server, &bob);
    thread::sleep(Duration::from_millis(700));
    bob.stop();
    assert!(cursor(&bob) > 0);
    let body = ann.body(&id).expect("body");
    let files = ann.files();
    damage_documents(&bob, damage);
    bob.start(&server.url());
    assert!(
        wait_until(RECOVER, || bob.session().status() == SyncStatus::Synced),
        "bob did not finish syncing"
    );
    settled(&server, &bob);
    settled(&server, &ann);
    assert_eq!(ann.body(&id), Some(body), "the content was pushed twice");
    assert_eq!(ann.files(), files);
    assert_eq!(bob.files(), files);
    assert_eq!(
        server
            .state_requests("client-bob")
            .first()
            .map(String::as_str),
        Some("space")
    );
}

#[test]
fn deleted_documents_are_fetched_again_instead_of_seeded_twice() {
    let _slot = Slot::take();
    lost_documents_case(|path, _| fs::remove_file(path).expect("remove"));
}

#[test]
fn a_corrupt_document_is_fetched_again_instead_of_seeded_twice() {
    let _slot = Slot::take();
    lost_documents_case(|path, _| fs::write(path, b"\xff\xfe not yjs").expect("corrupt"));
}

#[test]
fn a_server_restored_from_a_backup_gets_newer_content_back() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (ann, bob) = joined(&server);
    settled(&server, &ann);
    settled(&server, &bob);
    let backup = server.head_seq(SPACE);
    let id = shared_note(&ann, &bob);
    bob.edit_body(&id, |body| format!("{body}Written after the backup.\n"));
    assert!(wait_until(CONVERGE, || ann.body(&id) == bob.body(&id)));
    settled(&server, &ann);
    settled(&server, &bob);
    thread::sleep(Duration::from_millis(700));
    assert!(cursor(&ann) > backup);
    server.restore_backup_at(SPACE, backup);
    server.close_connections();
    let mut carl = Member::new(false, "carl", "client-carl");
    carl.start(&server.url());
    assert!(
        wait_until(RECOVER, || carl.body(&id).is_some()
            && carl.body(&id) == ann.body(&id)),
        "the restored server never got the newer content back"
    );
    assert!(wait_until(RECOVER, || carl.files() == ann.files()));
}

fn ever_failed(member: &Member) -> bool {
    member
        .watcher
        .statuses
        .lock()
        .expect("statuses")
        .iter()
        .any(|status| matches!(status, SyncStatus::Error(_)))
}

#[test]
fn network_errors_while_getting_a_token_are_retried() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.tokens.access_failures.store(3, Ordering::SeqCst);
    bob.start(&server.url());
    assert!(
        wait_until(RECOVER, || bob.session().status() == SyncStatus::Synced),
        "a network error while reading the token stopped the session"
    );
    assert!(!ever_failed(&bob));
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 0);
}

#[test]
fn a_refresh_that_fails_on_the_network_is_tried_again() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    server.reject_tokens_below(1);
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.tokens
        .refresh_failures
        .lock()
        .expect("failures")
        .push(SyncError::Network("timed out".to_owned()));
    bob.start(&server.url());
    assert!(
        wait_until(RECOVER, || bob.session().status() == SyncStatus::Synced),
        "a refresh that failed on the network stopped the session"
    );
    assert!(!ever_failed(&bob));
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 1);
}

#[test]
fn a_refresh_the_server_rejects_asks_to_sign_in_again() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    server.reject_tokens_below(1);
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.tokens
        .refresh_failures
        .lock()
        .expect("failures")
        .push(SyncError::Unauthorized);
    bob.start(&server.url());
    assert!(wait_until(CONVERGE, || bob.session().status()
        == SyncStatus::Error("Sign in again".to_owned())));
}

#[test]
fn the_socket_and_an_attachment_upload_share_one_token_refresh() {
    let _slot = Slot::take();
    let server = FakeServer::start();
    let (_ann, bob) = joined(&server);
    *bob.tokens.refresh_delay.lock().expect("delay") = Duration::from_millis(1_500);
    server.reject_tokens_below(1);
    bob.workspace
        .save_attachment("Shared notes.pdf", b"%PDF-1.7 tiny")
        .expect("attachment");
    assert!(
        wait_until(RECOVER, || bob.tokens.refreshing.load(Ordering::SeqCst)),
        "the upload never asked for a new token"
    );
    server.close_connections();
    assert!(
        wait_until(RECOVER, || server.uploads() == 1
            && bob.session().status() == SyncStatus::Synced),
        "the upload or the socket did not recover"
    );
    assert_eq!(bob.tokens.overlapping.load(Ordering::SeqCst), 0);
    assert_eq!(bob.tokens.refreshes.load(Ordering::SeqCst), 1);
    assert!(!ever_failed(&bob));
}

#[test]
fn stopping_returns_quickly_while_the_server_never_answers() {
    let _slot = Slot::take();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("address").port();
    let held = Arc::new(Mutex::new(Vec::new()));
    {
        let held = held.clone();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                held.lock().expect("held").push(stream);
            }
        });
    }
    let mut bob = Member::new(false, "bob", "client-bob");
    bob.start(&format!("http://127.0.0.1:{port}"));
    assert!(wait_until(CONVERGE, || !held
        .lock()
        .expect("held")
        .is_empty()));
    let id = bob.create("Written while connecting", "Kept on disk.\n");
    assert!(wait_until(CONVERGE, || pending_count(&bob) > 0));
    let started = Instant::now();
    bob.stop();
    let took = started.elapsed();
    assert!(took < Duration::from_secs(3), "stop took {took:?}");
    let store = SyncStore::open(bob.workspace.root()).expect("store");
    assert!(
        store
            .load_doc(&plec_sync::doc::object_doc_id(&id))
            .expect("load")
            .is_some(),
        "the documents were not saved on stop"
    );
}
