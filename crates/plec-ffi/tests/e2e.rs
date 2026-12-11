use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use plec_ffi::{
    Language, ObjectDraft, ObjectPatch, ObjectType, PresenceRecord, SyncAccount, SyncFailure,
    SyncObserver, SyncPhase, SyncProgress, SyncSession, SyncSpaces, SyncState, SyncTokens,
    Workspace, sync_link,
};
use tempfile::TempDir;

const CONVERGE: Duration = Duration::from_secs(60);

fn variable(name: &str) -> String {
    std::env::var(name)
        .ok()
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| panic!("{name} is required when PLEC_SYNC_E2E=1"))
}

fn enabled() -> bool {
    std::env::var("PLEC_SYNC_E2E").is_ok_and(|value| value.trim() == "1")
}

struct Tokens {
    account: Arc<SyncAccount>,
    access: Mutex<String>,
    refresh_token: Mutex<Option<String>>,
}

impl SyncTokens for Tokens {
    fn access_token(&self) -> Result<String, SyncFailure> {
        Ok(self.access.lock().expect("access").clone())
    }

    fn refresh(&self) -> Result<String, SyncFailure> {
        let current = self.refresh_token.lock().expect("refresh").clone();
        let Some(current) = current else {
            return Err(SyncFailure::Unauthorized {
                message: "no refresh token was given".to_owned(),
            });
        };
        let tokens = self.account.refresh(current)?;
        *self.access.lock().expect("access") = tokens.access_token.clone();
        *self.refresh_token.lock().expect("refresh") = Some(tokens.refresh_token);
        Ok(tokens.access_token)
    }
}

#[derive(Default)]
struct Steps {
    seen: Mutex<Vec<SyncPhase>>,
}

impl SyncProgress for Steps {
    fn progress(&self, phase: SyncPhase, _completed: u64, _total: u64) {
        self.seen.lock().expect("steps").push(phase);
    }

    fn is_cancelled(&self) -> bool {
        false
    }
}

#[derive(Default)]
struct Observer {
    presence: Mutex<Vec<PresenceRecord>>,
    remote: Mutex<Vec<String>>,
    problems: Mutex<Vec<String>>,
}

impl SyncObserver for Observer {
    fn status_changed(&self, _status: SyncState) {}

    fn presence_changed(&self, members: Vec<PresenceRecord>) {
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
    folder: String,
    user_id: String,
    client_id: String,
    tokens: Arc<Tokens>,
    spaces: Arc<SyncSpaces>,
    teams: Vec<String>,
}

impl Member {
    fn new(server: &str, label: &str, suffix: &str) -> Self {
        let account = SyncAccount::new(server.to_owned());
        let access = variable(&format!("PLEC_SYNC_TEST_TOKEN_{suffix}"));
        let refresh = std::env::var(format!("PLEC_SYNC_TEST_REFRESH_{suffix}"))
            .ok()
            .filter(|value| !value.trim().is_empty());
        let me = account.me(access.clone()).expect("the token is accepted");
        let directory = tempfile::tempdir().expect("tempdir");
        let folder = directory
            .path()
            .join(format!("Space of {label}"))
            .display()
            .to_string();
        let client_id = format!("e2e-{label}-{}", stamp());
        Self {
            _directory: directory,
            folder,
            user_id: me.user.id,
            spaces: SyncSpaces::new(server.to_owned(), client_id.clone()),
            client_id,
            tokens: Arc::new(Tokens {
                account,
                access: Mutex::new(access),
                refresh_token: Mutex::new(refresh),
            }),
            teams: me.teams.into_iter().map(|team| team.id).collect(),
        }
    }

    fn presence(&self) -> PresenceRecord {
        PresenceRecord {
            client_id: self.client_id.clone(),
            user_id: self.user_id.clone(),
            name: self.client_id.clone(),
            color: "#4C8DFF".to_owned(),
            object_id: None,
            editing: false,
        }
    }

    fn start(&self, workspace: &Arc<Workspace>, observer: Arc<Observer>) -> Arc<SyncSession> {
        SyncSession::start(
            workspace.clone(),
            self.client_id.clone(),
            self.presence(),
            self.tokens.clone(),
            observer,
        )
        .expect("start session")
    }
}

fn stamp() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("clock")
        .as_millis()
}

fn space_files(root: &str) -> BTreeMap<String, String> {
    let root = Path::new(root);
    let mut found = BTreeMap::new();
    for folder in ["Papers", "Concepts", "Ideas", "Directions", "Boards"] {
        collect(root, &root.join(folder), &mut found);
    }
    found
}

fn collect(root: &Path, folder: &Path, found: &mut BTreeMap<String, String>) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect(root, &path, found);
        } else if let Ok(text) = fs::read_to_string(&path) {
            let relative = path
                .strip_prefix(root)
                .expect("inside the space")
                .display()
                .to_string();
            found.insert(relative, text);
        }
    }
}

fn eventually(what: &str, check: impl Fn() -> bool) {
    let deadline = Instant::now() + CONVERGE;
    while Instant::now() < deadline {
        if check() {
            return;
        }
        thread::sleep(Duration::from_millis(100));
    }
    panic!("timed out waiting for {what}");
}

fn draft(object_type: ObjectType, title: &str, body: &str) -> ObjectDraft {
    ObjectDraft {
        object_type,
        title: title.to_owned(),
        fields: Vec::new(),
        tags: Vec::new(),
        body: body.to_owned(),
    }
}

fn body_patch(body: String) -> ObjectPatch {
    ObjectPatch {
        title: None,
        changed_fields: Vec::new(),
        cleared_fields: Vec::new(),
        tags: None,
        body: Some(body),
    }
}

#[test]
fn two_members_edit_one_space_through_a_running_server() {
    if !enabled() {
        eprintln!("skipped: set PLEC_SYNC_E2E=1 with PLEC_SYNC_URL and two test tokens");
        return;
    }
    let server = variable("PLEC_SYNC_URL");
    let ada = Member::new(&server, "ada", "A");
    let bob = Member::new(&server, "bob", "B");
    assert_ne!(ada.user_id, bob.user_id);
    let team = std::env::var("PLEC_SYNC_TEST_TEAM")
        .ok()
        .filter(|value| !value.trim().is_empty())
        .or_else(|| {
            ada.teams
                .iter()
                .find(|team| bob.teams.contains(team))
                .cloned()
        })
        .expect("the two accounts share a team");

    let ada_space = Workspace::open(ada.folder.clone(), Language::English, true).expect("open");
    let shared = ada
        .spaces
        .share(
            ada_space.clone(),
            team.clone(),
            format!("E2E {}", stamp()),
            ada.presence(),
            ada.tokens.clone(),
            Arc::new(Steps::default()),
        )
        .expect("share");
    assert_eq!(shared.team.id, team);
    assert!(
        ada.spaces
            .list(ada.tokens.access_token().expect("token"))
            .expect("list")
            .iter()
            .any(|space| space.id == shared.id)
    );

    let steps = Arc::new(Steps::default());
    let joined = bob
        .spaces
        .join(
            shared.id.clone(),
            bob.folder.clone(),
            bob.presence(),
            bob.tokens.clone(),
            steps.clone(),
        )
        .expect("join");
    assert_eq!(
        steps.seen.lock().expect("steps").last(),
        Some(&SyncPhase::Finishing)
    );
    let expected = space_files(&ada_space.root_path());
    assert!(!expected.is_empty());
    assert_eq!(space_files(&joined), expected);
    assert_eq!(
        sync_link(joined.clone()).map(|link| link.space_id),
        Some(shared.id.clone())
    );
    let bob_space = Workspace::open(joined, Language::English, false).expect("open joined");

    let ada_observer = Arc::new(Observer::default());
    let bob_observer = Arc::new(Observer::default());
    let ada_session = ada.start(&ada_space, ada_observer.clone());
    let bob_session = bob.start(&bob_space, bob_observer.clone());
    eventually("both sessions to sync", || {
        ada_session.status() == SyncState::Synced && bob_session.status() == SyncState::Synced
    });

    let idea = ada_space
        .create_object(draft(ObjectType::IDEA, "Shared idea", "Written by Ada"))
        .expect("create");
    eventually("Ada's idea to reach Bob", || {
        bob_space
            .get_object(idea.id.clone())
            .is_ok_and(|detail| detail.body == idea.body)
    });
    eventually("Bob to hear about the remote change", || {
        bob_observer
            .remote
            .lock()
            .expect("remote")
            .contains(&idea.id)
    });

    let seen_by_bob = bob_space.get_object(idea.id.clone()).expect("Bob's copy");
    let answered = bob_space
        .update_object(
            idea.id.clone(),
            body_patch(format!("{}\n\nBob agrees.", seen_by_bob.body.trim_end())),
            seen_by_bob.revision,
        )
        .expect("Bob edits");
    eventually("Bob's edit to reach Ada", || {
        ada_space
            .get_object(idea.id.clone())
            .is_ok_and(|detail| detail.body == answered.body)
    });

    let concept = ada_space
        .create_object(draft(ObjectType::CONCEPT, "Ada at the same time", "One"))
        .expect("Ada creates");
    let direction = bob_space
        .create_object(draft(ObjectType::DIRECTION, "Bob at the same time", "Two"))
        .expect("Bob creates");
    eventually("both spaces to hold the same files", || {
        let left = space_files(&ada_space.root_path());
        left.len() == expected.len() + 3 && left == space_files(&bob_space.root_path())
    });
    assert!(ada_space.get_object(direction.id.clone()).is_ok());
    assert!(bob_space.get_object(concept.id.clone()).is_ok());

    eventually("Ada to see Bob online", || {
        ada_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| member.user_id == bob.user_id)
    });
    bob_session.set_viewing(Some(idea.id.clone()));
    eventually("Ada to see what Bob is viewing", || {
        ada_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| {
                member.user_id == bob.user_id && member.object_id == Some(idea.id.clone())
            })
    });

    assert!(ada_observer.problems.lock().expect("problems").is_empty());
    assert!(bob_observer.problems.lock().expect("problems").is_empty());
    ada_session.stop();
    bob_session.stop();
    assert_eq!(ada_session.status(), SyncState::Offline);
    assert_eq!(
        space_files(&ada_space.root_path()),
        space_files(&bob_space.root_path())
    );
}
