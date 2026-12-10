use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use plec_ffi::{
    Language, LinkRecord, ObjectDraft, ObjectType, PresenceRecord, SharedSpaceRecord, SyncAccount,
    SyncFailure, SyncObserver, SyncPhase, SyncProgress, SyncSession, SyncSpaces, SyncState,
    SyncTokens, WaitLimits, Workspace, default_sync_server, sync_link,
};
use plec_sync::fake_server::{FakeServer, FakeTeam};
use tempfile::TempDir;

const CONVERGE: Duration = Duration::from_secs(20);
const GIVE_UP: Duration = Duration::from_secs(2);
const PATIENT: Duration = Duration::from_secs(600);
const RETURNS_WITHIN: Duration = Duration::from_secs(20);
const TEAM_ID: &str = "org_lab";

struct Tokens {
    account: Arc<SyncAccount>,
    access: Mutex<String>,
    refresh_token: Mutex<String>,
    refreshes: AtomicUsize,
}

impl Tokens {
    fn access(&self) -> String {
        self.access.lock().expect("access").clone()
    }
}

impl SyncTokens for Tokens {
    fn access_token(&self) -> Result<String, SyncFailure> {
        Ok(self.access())
    }

    fn refresh(&self) -> Result<String, SyncFailure> {
        let current = self.refresh_token.lock().expect("refresh").clone();
        let tokens = self.account.refresh(current)?;
        *self.access.lock().expect("access") = tokens.access_token.clone();
        *self.refresh_token.lock().expect("refresh") = tokens.refresh_token;
        self.refreshes.fetch_add(1, Ordering::SeqCst);
        Ok(tokens.access_token)
    }
}

#[derive(Default)]
struct Steps {
    seen: Mutex<Vec<(SyncPhase, u64, u64)>>,
    cancelled: AtomicBool,
}

impl SyncProgress for Steps {
    fn progress(&self, phase: SyncPhase, completed: u64, total: u64) {
        self.seen
            .lock()
            .expect("steps")
            .push((phase, completed, total));
    }

    fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }
}

impl Steps {
    fn all(&self) -> Vec<(SyncPhase, u64, u64)> {
        self.seen.lock().expect("steps").clone()
    }

    fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
    }
}

#[derive(Default)]
struct Observer {
    statuses: Mutex<Vec<SyncState>>,
    presence: Mutex<Vec<PresenceRecord>>,
    remote: Mutex<HashSet<String>>,
}

impl SyncObserver for Observer {
    fn status_changed(&self, status: SyncState) {
        self.statuses.lock().expect("statuses").push(status);
    }

    fn presence_changed(&self, members: Vec<PresenceRecord>) {
        *self.presence.lock().expect("presence") = members;
    }

    fn remote_objects_changed(&self, object_ids: Vec<String>) {
        self.remote.lock().expect("remote").extend(object_ids);
    }

    fn problems_reported(&self, _problems: Vec<String>) {}
}

struct Member {
    _directory: TempDir,
    folder: String,
    user: String,
    client_id: String,
    tokens: Arc<Tokens>,
    spaces: Arc<SyncSpaces>,
}

impl Member {
    fn new(server: &FakeServer, user: &str) -> Self {
        server.add_team(
            user,
            FakeTeam {
                id: TEAM_ID.to_owned(),
                name: "Lab".to_owned(),
                role: "org:member".to_owned(),
            },
        );
        let account = SyncAccount::new(server.url());
        let signed_in = account
            .exchange(FakeServer::sign_in_code(user))
            .expect("exchange");
        let directory = tempfile::tempdir().expect("tempdir");
        let folder = directory
            .path()
            .join(format!("Space of {user}"))
            .display()
            .to_string();
        let client_id = format!("client-{user}");
        Self {
            _directory: directory,
            folder,
            user: user.to_owned(),
            spaces: SyncSpaces::new(server.url(), client_id.clone()),
            client_id,
            tokens: Arc::new(Tokens {
                account,
                access: Mutex::new(signed_in.access_token),
                refresh_token: Mutex::new(signed_in.refresh_token),
                refreshes: AtomicUsize::new(0),
            }),
        }
    }

    fn presence(&self) -> PresenceRecord {
        PresenceRecord {
            client_id: self.client_id.clone(),
            user_id: self.user.clone(),
            name: self.user.to_uppercase(),
            color: "#4C8DFF".to_owned(),
            object_id: None,
            editing: false,
        }
    }

    fn open(&self, starter: bool) -> Arc<Workspace> {
        Workspace::open(self.folder.clone(), Language::English, starter).expect("open space")
    }

    fn share(&self, workspace: &Arc<Workspace>, steps: Arc<Steps>) -> plec_ffi::SharedSpaceRecord {
        self.spaces
            .share(
                workspace.clone(),
                TEAM_ID.to_owned(),
                "Thesis".to_owned(),
                self.presence(),
                self.tokens.clone(),
                steps,
            )
            .expect("share")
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

impl Member {
    fn spaces_with(&self, server: &FakeServer, limits: WaitLimits) -> Arc<SyncSpaces> {
        SyncSpaces::with_wait_limits(server.url(), self.client_id.clone(), limits)
    }

    fn try_share(
        &self,
        spaces: &Arc<SyncSpaces>,
        workspace: &Arc<Workspace>,
        steps: &Arc<Steps>,
    ) -> Result<SharedSpaceRecord, SyncFailure> {
        let (spaces, workspace, steps) = (spaces.clone(), workspace.clone(), steps.clone());
        let (presence, tokens) = (self.presence(), self.tokens.clone());
        returns_in_time("share", move || {
            spaces.share(
                workspace,
                TEAM_ID.to_owned(),
                "Thesis".to_owned(),
                presence,
                tokens,
                steps,
            )
        })
    }

    fn try_join(
        &self,
        spaces: &Arc<SyncSpaces>,
        space_id: &str,
        steps: &Arc<Steps>,
    ) -> Result<String, SyncFailure> {
        let (spaces, steps) = (spaces.clone(), steps.clone());
        let (space_id, folder) = (space_id.to_owned(), self.folder.clone());
        let (presence, tokens) = (self.presence(), self.tokens.clone());
        returns_in_time("join", move || {
            spaces.join(space_id, folder, presence, tokens, steps)
        })
    }
}

fn returns_in_time<T: Send + 'static>(what: &str, work: impl FnOnce() -> T + Send + 'static) -> T {
    let (sender, receiver) = mpsc::channel();
    thread::spawn(move || {
        let _ = sender.send(work());
    });
    receiver
        .recv_timeout(RETURNS_WITHIN)
        .unwrap_or_else(|_| panic!("{what} did not return within {RETURNS_WITHIN:?}"))
}

fn cancelled_soon() -> Arc<Steps> {
    let steps = Arc::new(Steps::default());
    let cancelling = steps.clone();
    thread::spawn(move || {
        thread::sleep(Duration::from_millis(300));
        cancelling.cancel();
    });
    steps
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
        thread::sleep(Duration::from_millis(50));
    }
    panic!("timed out waiting for {what}");
}

#[test]
fn account_calls_reach_the_server_and_map_their_answers() {
    let server = FakeServer::start();
    server.add_team(
        "ada",
        FakeTeam {
            id: TEAM_ID.to_owned(),
            name: "Lab".to_owned(),
            role: "org:admin".to_owned(),
        },
    );
    let account = SyncAccount::new(server.url());
    assert_eq!(account.server(), server.url());
    assert_eq!(
        account.sign_in_url("a b".to_owned()),
        format!("{}/app/signin?state=a%20b", server.url())
    );
    assert_eq!(account.team_page_url(), format!("{}/team", server.url()));

    let tokens = account
        .exchange(FakeServer::sign_in_code("ada"))
        .expect("exchange");
    assert_eq!(tokens.access_token, "token-ada-0");
    assert_eq!(tokens.user.id, "ada");
    assert_eq!(tokens.user.name, "Ada");
    assert_eq!(tokens.user.email, "ada@example.com");
    assert_eq!(tokens.user.image_url, None);

    let me = account.me(tokens.access_token.clone()).expect("me");
    assert_eq!(me.user, tokens.user);
    assert_eq!(me.teams.len(), 1);
    assert_eq!(me.teams[0].id, TEAM_ID);
    assert_eq!(me.teams[0].role, "org:admin");

    let rotated = account
        .refresh(tokens.refresh_token.clone())
        .expect("refresh");
    assert_ne!(rotated.refresh_token, tokens.refresh_token);
    assert!(matches!(
        account.refresh(tokens.refresh_token.clone()),
        Err(SyncFailure::Unauthorized { .. })
    ));
    assert!(matches!(
        account.me("not-a-token".to_owned()),
        Err(SyncFailure::Unauthorized { .. })
    ));
    assert!(matches!(
        account.exchange("unknown".to_owned()),
        Err(SyncFailure::Rejected { .. })
    ));

    account.sign_out(rotated.access_token).expect("sign out");
    assert_eq!(server.signed_out(), vec!["ada".to_owned()]);
}

#[test]
fn team_calls_create_invite_answer_and_leave() {
    let server = FakeServer::start();
    let account = SyncAccount::new(server.url());
    let ada = "token-ada".to_owned();
    let bob = "token-bob".to_owned();
    let team = account
        .create_team(ada.clone(), " Lab ".to_owned())
        .expect("create");
    assert_eq!(team.name, "Lab");
    assert_eq!(team.role, "org:admin");
    assert!(matches!(
        account.create_team(ada.clone(), "  ".to_owned()),
        Err(SyncFailure::InvalidArgument { .. })
    ));
    assert!(matches!(
        account.invite(ada.clone(), team.id.clone(), vec![" ".to_owned()], None),
        Err(SyncFailure::InvalidArgument { .. })
    ));

    let sent = account
        .invite(
            ada.clone(),
            team.id.clone(),
            vec!["bob@example.com".to_owned(), "cy@example.com".to_owned()],
            None,
        )
        .expect("invite");
    assert_eq!(sent.len(), 2);
    assert_eq!(sent[0].role, "org:member");
    assert!(matches!(
        account.invite(
            bob.clone(),
            team.id.clone(),
            vec!["dee@example.com".to_owned()],
            None
        ),
        Err(SyncFailure::Refused { status: 403, .. })
    ));
    match account.invite(
        ada.clone(),
        team.id.clone(),
        vec!["ada@example.com".to_owned()],
        None,
    ) {
        Err(SyncFailure::Refused { status, message }) => {
            assert_eq!(status, 409);
            assert!(message.contains("ada@example.com"), "{message}");
        }
        other => panic!("unexpected {other:?}"),
    }

    let pending = account.invitations(bob.clone()).expect("bob's invitations");
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].team_id, team.id);
    assert_eq!(pending[0].team_name, "Lab");
    assert_eq!(pending[0].email, "bob@example.com");
    assert_eq!(pending[0].inviter_name.as_deref(), Some("Ada"));
    let joined = account
        .accept_invitation(bob.clone(), pending[0].id.clone())
        .expect("accept");
    assert_eq!(joined.id, team.id);
    assert_eq!(joined.role, "org:member");
    assert_eq!(account.me(bob.clone()).expect("me").teams, vec![joined]);
    assert!(matches!(
        account.accept_invitation(bob.clone(), pending[0].id.clone()),
        Err(SyncFailure::Refused { status: 404, .. })
    ));

    let for_cy = account.invitations("token-cy".to_owned()).expect("cy's");
    account
        .decline_invitation("token-cy".to_owned(), for_cy[0].id.clone())
        .expect("decline");
    assert!(
        account
            .team_invitations(ada.clone(), team.id.clone())
            .expect("pending")
            .is_empty()
    );

    let members = account
        .team_members(bob.clone(), team.id.clone())
        .expect("members");
    let emails: Vec<Option<String>> = members.iter().map(|member| member.email.clone()).collect();
    assert_eq!(
        emails,
        vec![
            Some("ada@example.com".to_owned()),
            Some("bob@example.com".to_owned())
        ]
    );

    let dee = account
        .invite(
            ada.clone(),
            team.id.clone(),
            vec!["dee@example.com".to_owned()],
            Some("org:admin".to_owned()),
        )
        .expect("invite an admin");
    assert_eq!(dee[0].role, "org:admin");
    account
        .revoke_invitation(ada.clone(), team.id.clone(), dee[0].id.clone())
        .expect("revoke");
    assert!(
        account
            .invitations("token-dee".to_owned())
            .expect("dee's")
            .is_empty()
    );

    account
        .remove_member(ada.clone(), team.id.clone(), "bob".to_owned())
        .expect("remove");
    assert!(account.me(bob.clone()).expect("me").teams.is_empty());
    account
        .leave_team(ada.clone(), team.id.clone())
        .expect("leave");
    assert!(account.me(ada).expect("me").teams.is_empty());
    assert!(matches!(
        account.team_members(bob, team.id),
        Err(SyncFailure::Refused { status: 403, .. })
    ));
}

#[test]
fn the_default_server_is_plec_unless_overridden() {
    let server = default_sync_server();
    match std::env::var("PLEC_SYNC_URL") {
        Ok(value) if !value.trim().is_empty() => assert_eq!(server, value.trim()),
        _ => assert_eq!(server, "https://sync.plec.dev"),
    }
}

#[test]
fn sharing_uploads_the_space_and_links_it() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    let steps = Arc::new(Steps::default());
    let shared = ada.share(&workspace, steps.clone());

    assert_eq!(shared.name, "Thesis");
    assert_eq!(shared.team.id, TEAM_ID);
    assert_eq!(
        sync_link(workspace.root_path()),
        Some(LinkRecord {
            server: server.url(),
            space_id: shared.id.clone(),
            user_id: "ada".to_owned(),
        })
    );
    let stored = server.stored_doc_ids(&shared.id);
    assert!(stored.contains(&"space".to_owned()));
    assert!(stored.iter().filter(|id| id.starts_with("o:")).count() >= 5);
    assert!(stored.iter().any(|id| id.starts_with("b:")));

    let seen = steps.all();
    assert_eq!(seen.first().map(|step| step.0), Some(SyncPhase::Preparing));
    assert_eq!(seen.last().map(|step| step.0), Some(SyncPhase::Finishing));
    let sending: Vec<&(SyncPhase, u64, u64)> = seen
        .iter()
        .filter(|step| step.0 == SyncPhase::SendingDocuments)
        .collect();
    assert!(!sending.is_empty());
    assert!(sending.windows(2).all(|pair| pair[0].1 <= pair[1].1));
    let last = sending.last().expect("sending");
    assert!(last.2 > 0);
    assert_eq!(last.1, last.2);

    let listed = ada.spaces.list(ada.tokens.access()).expect("list");
    assert_eq!(listed, vec![shared.clone()]);

    let again = ada.spaces.share(
        workspace.clone(),
        TEAM_ID.to_owned(),
        "Thesis".to_owned(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(matches!(again, Err(SyncFailure::InvalidArgument { .. })));
    assert_eq!(server.space_ids().len(), 1);
}

#[test]
fn sharing_refreshes_an_expired_access_token_once() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    server.reject_tokens_below(1);
    let workspace = ada.open(false);
    ada.share(&workspace, Arc::new(Steps::default()));
    assert_eq!(ada.tokens.refreshes.load(Ordering::SeqCst), 1);
}

#[test]
fn sharing_fails_cleanly_when_the_server_cannot_be_reached() {
    let mut server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    server.stop();
    drop(server);
    let failed = ada.spaces.share(
        workspace.clone(),
        TEAM_ID.to_owned(),
        "Thesis".to_owned(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(matches!(failed, Err(SyncFailure::Network { .. })));
    assert_eq!(sync_link(workspace.root_path()), None);
    assert!(
        !Path::new(&workspace.root_path())
            .join(".plec/sync")
            .exists()
    );
}

fn assert_not_shared(server: &FakeServer, workspace: &Arc<Workspace>) {
    assert!(server.space_ids().is_empty());
    assert_eq!(sync_link(workspace.root_path()), None);
    assert!(
        !Path::new(&workspace.root_path())
            .join(".plec/sync")
            .exists()
    );
}

#[test]
fn a_share_whose_upload_fails_is_undone_and_can_be_tried_again() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    let attachments = Path::new(&workspace.root_path()).join("Attachments");
    fs::create_dir_all(&attachments).expect("attachments");
    fs::write(attachments.join("paper.pdf"), b"%PDF-1.7 paper").expect("attachment");
    server.fail_uploads(true);
    let failed = ada.spaces.share(
        workspace.clone(),
        TEAM_ID.to_owned(),
        "Thesis".to_owned(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(
        matches!(failed, Err(SyncFailure::Rejected { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);

    server.fail_uploads(false);
    let shared = ada.share(&workspace, Arc::new(Steps::default()));
    assert_eq!(server.space_ids(), vec![shared.id]);
}

#[test]
fn a_share_whose_session_fails_is_undone() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    server.reject_members(true);
    let failed = ada.spaces.share(
        workspace.clone(),
        TEAM_ID.to_owned(),
        "Thesis".to_owned(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(
        matches!(failed, Err(SyncFailure::Rejected { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);
}

#[test]
fn sharing_gives_up_when_the_sync_server_stays_unreachable() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    server.refuse_sync(true);
    let spaces = ada.spaces_with(
        &server,
        WaitLimits {
            offline: GIVE_UP,
            stall: PATIENT,
        },
    );
    let failed = ada.try_share(&spaces, &workspace, &Arc::new(Steps::default()));
    assert!(
        matches!(failed, Err(SyncFailure::Network { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);
}

#[test]
fn sharing_gives_up_when_the_upload_stops_moving() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    server.rate_limit_next_pushes(u64::MAX);
    let spaces = ada.spaces_with(
        &server,
        WaitLimits {
            offline: PATIENT,
            stall: GIVE_UP,
        },
    );
    let failed = ada.try_share(&spaces, &workspace, &Arc::new(Steps::default()));
    assert!(
        matches!(failed, Err(SyncFailure::Network { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);
}

#[test]
fn a_cancelled_share_is_undone() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    server.refuse_sync(true);
    let failed = ada.try_share(&ada.spaces, &workspace, &cancelled_soon());
    assert!(
        matches!(failed, Err(SyncFailure::Cancelled { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);
}

#[test]
fn a_share_cancelled_before_it_starts_creates_nothing() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    let steps = Arc::new(Steps::default());
    steps.cancel();
    let failed = ada.try_share(&ada.spaces, &workspace, &steps);
    assert!(
        matches!(failed, Err(SyncFailure::Cancelled { .. })),
        "{failed:?}"
    );
    assert_not_shared(&server, &workspace);
}

#[test]
fn sharing_into_a_team_the_user_is_not_in_is_rejected() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(false);
    let failed = ada.spaces.share(
        workspace.clone(),
        "org_other".to_owned(),
        "Thesis".to_owned(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(matches!(failed, Err(SyncFailure::Rejected { .. })));
    assert_eq!(sync_link(workspace.root_path()), None);
}

#[test]
fn joining_downloads_a_shared_space_into_a_new_folder() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let workspace = ada.open(true);
    let shared = ada.share(&workspace, Arc::new(Steps::default()));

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
        fs::canonicalize(&joined).expect("joined"),
        fs::canonicalize(&bob.folder).expect("folder")
    );
    let expected = space_files(&workspace.root_path());
    assert!(!expected.is_empty());
    assert_eq!(space_files(&joined), expected);
    assert_eq!(
        sync_link(joined.clone()).map(|link| (link.space_id, link.user_id)),
        Some((shared.id.clone(), "bob".to_owned()))
    );

    let seen = steps.all();
    assert_eq!(seen.first().map(|step| step.0), Some(SyncPhase::Preparing));
    assert_eq!(seen.last().map(|step| step.0), Some(SyncPhase::Finishing));
    let last = seen.last().expect("finishing");
    assert!(last.2 > 0);
    assert_eq!(last.1, last.2);

    let members = bob
        .spaces
        .members(bob.tokens.access(), shared.id.clone())
        .expect("members");
    let names: Vec<String> = members
        .iter()
        .map(|member| member.user_id.clone())
        .collect();
    assert_eq!(names, vec!["ada".to_owned(), "bob".to_owned()]);
}

#[test]
fn joining_refuses_a_folder_that_already_has_files() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let shared = ada.share(&ada.open(false), Arc::new(Steps::default()));
    fs::create_dir_all(&bob.folder).expect("folder");
    let keep = Path::new(&bob.folder).join("notes.txt");
    fs::write(&keep, "mine").expect("write");
    let failed = bob.spaces.join(
        shared.id,
        bob.folder.clone(),
        bob.presence(),
        bob.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(matches!(failed, Err(SyncFailure::InvalidArgument { .. })));
    assert_eq!(fs::read_to_string(&keep).expect("kept"), "mine");
    assert!(!Path::new(&bob.folder).join(".plec").exists());
}

#[test]
fn joining_a_space_of_another_team_leaves_no_folder_behind() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let shared = ada.share(&ada.open(false), Arc::new(Steps::default()));
    let directory = tempfile::tempdir().expect("tempdir");
    let folder = directory.path().join("Joined").display().to_string();
    let stranger = Member::new(&server, "eve");
    server.reject_members(true);
    let failed = stranger.spaces.join(
        shared.id,
        folder.clone(),
        stranger.presence(),
        stranger.tokens.clone(),
        Arc::new(Steps::default()),
    );
    assert!(matches!(failed, Err(SyncFailure::Rejected { .. })));
    assert!(!Path::new(&folder).exists());
}

#[test]
fn joining_gives_up_when_the_sync_server_stays_unreachable() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let shared = ada.share(&ada.open(false), Arc::new(Steps::default()));
    server.refuse_sync(true);
    let spaces = bob.spaces_with(
        &server,
        WaitLimits {
            offline: GIVE_UP,
            stall: PATIENT,
        },
    );
    let failed = bob.try_join(&spaces, &shared.id, &Arc::new(Steps::default()));
    assert!(
        matches!(failed, Err(SyncFailure::Network { .. })),
        "{failed:?}"
    );
    assert!(!Path::new(&bob.folder).exists());
}

#[test]
fn a_cancelled_join_removes_the_folder_it_made() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let shared = ada.share(&ada.open(false), Arc::new(Steps::default()));
    server.refuse_sync(true);
    let failed = bob.try_join(&bob.spaces, &shared.id, &cancelled_soon());
    assert!(
        matches!(failed, Err(SyncFailure::Cancelled { .. })),
        "{failed:?}"
    );
    assert!(!Path::new(&bob.folder).exists());
}

#[test]
fn a_cancelled_join_into_an_empty_folder_leaves_it_empty() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let shared = ada.share(&ada.open(false), Arc::new(Steps::default()));
    fs::create_dir_all(&bob.folder).expect("folder");
    fs::write(Path::new(&bob.folder).join(".DS_Store"), b"finder").expect("finder file");
    server.refuse_sync(true);
    let failed = bob.try_join(&bob.spaces, &shared.id, &cancelled_soon());
    assert!(
        matches!(failed, Err(SyncFailure::Cancelled { .. })),
        "{failed:?}"
    );
    let left: Vec<String> = fs::read_dir(&bob.folder)
        .expect("folder kept")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(left, vec![".DS_Store".to_owned()]);
}

#[test]
fn a_session_carries_edits_between_members_and_shows_who_is_online() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let ada_space = ada.open(true);
    let shared = ada.share(&ada_space, Arc::new(Steps::default()));
    let joined = bob
        .spaces
        .join(
            shared.id,
            bob.folder.clone(),
            bob.presence(),
            bob.tokens.clone(),
            Arc::new(Steps::default()),
        )
        .expect("join");
    let bob_space = Workspace::open(joined, Language::English, false).expect("open joined");

    let ada_observer = Arc::new(Observer::default());
    let bob_observer = Arc::new(Observer::default());
    let ada_session = ada.start(&ada_space, ada_observer.clone());
    let bob_session = bob.start(&bob_space, bob_observer.clone());
    eventually("both sessions to sync", || {
        ada_session.status() == SyncState::Synced && bob_session.status() == SyncState::Synced
    });

    let created = ada_space
        .create_object(ObjectDraft {
            object_type: ObjectType::Idea,
            title: "Shared idea".to_owned(),
            fields: Vec::new(),
            tags: Vec::new(),
            body: "Written by Ada".to_owned(),
        })
        .expect("create");
    let written = ada_space
        .get_object(created.id.clone())
        .expect("Ada's idea");
    assert!(written.body.contains("Written by Ada"));
    eventually("the idea to reach Bob", || {
        bob_space
            .get_object(created.id.clone())
            .is_ok_and(|detail| detail.body == written.body)
    });
    eventually("Bob to hear about the remote change", || {
        bob_observer
            .remote
            .lock()
            .expect("remote")
            .contains(&created.id)
    });

    eventually("Ada to see Bob online", || {
        ada_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| member.user_id == "bob")
    });
    bob_session.set_viewing(Some(created.id.clone()));
    eventually("Ada to see what Bob is viewing", || {
        ada_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| member.user_id == "bob" && member.object_id == Some(created.id.clone()))
    });
    bob_session.set_editing(true);
    eventually("Ada to see that Bob is editing", || {
        ada_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| member.user_id == "bob" && member.editing)
    });
    assert!(
        bob_observer
            .presence
            .lock()
            .expect("presence")
            .iter()
            .any(|member| member.user_id == "bob" && member.editing)
    );
    assert!(
        ada_observer
            .statuses
            .lock()
            .expect("statuses")
            .contains(&SyncState::Synced)
    );

    ada_session.stop();
    bob_session.stop();
    assert_eq!(ada_session.status(), SyncState::Offline);
    ada_session.stop();
}

#[test]
fn an_unshared_space_gets_no_session_and_stays_untouched() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let workspace = ada.open(true);
    assert_eq!(sync_link(workspace.root_path()), None);
    let started = SyncSession::start(
        workspace.clone(),
        ada.client_id.clone(),
        ada.presence(),
        ada.tokens.clone(),
        Arc::new(Observer::default()),
    );
    assert!(matches!(started, Err(SyncFailure::InvalidArgument { .. })));
    assert!(
        !Path::new(&workspace.root_path())
            .join(".plec/sync")
            .exists()
    );
    assert_eq!(server.pushes(), 0);
}

#[test]
fn a_note_edited_while_plec_was_closed_keeps_the_edit_after_a_teammate_changed_it() {
    let server = FakeServer::start();
    let ada = Member::new(&server, "ada");
    let bob = Member::new(&server, "bob");
    let ada_space = ada.open(false);
    let shared = ada.share(&ada_space, Arc::new(Steps::default()));
    let joined = bob
        .spaces
        .join(
            shared.id,
            bob.folder.clone(),
            bob.presence(),
            bob.tokens.clone(),
            Arc::new(Steps::default()),
        )
        .expect("join");
    let bob_space = Workspace::open(joined.clone(), Language::English, false).expect("open");
    let ada_session = ada.start(&ada_space, Arc::new(Observer::default()));
    let bob_session = bob.start(&bob_space, Arc::new(Observer::default()));
    eventually("both sessions to sync", || {
        ada_session.status() == SyncState::Synced && bob_session.status() == SyncState::Synced
    });
    let idea = ada_space
        .create_object(ObjectDraft {
            object_type: ObjectType::Idea,
            title: "Shared idea".to_owned(),
            fields: Vec::new(),
            tags: Vec::new(),
            body: "Line one".to_owned(),
        })
        .expect("create");
    eventually("the idea to reach Bob", || {
        bob_space.get_object(idea.id.clone()).is_ok()
    });
    let path = Path::new(&joined).join(&bob_space.get_object(idea.id.clone()).expect("idea").path);
    bob_session.stop();
    bob_space.stop_watching();
    drop(bob_session);
    drop(bob_space);
    thread::sleep(Duration::from_millis(300));

    let text = fs::read_to_string(&path).expect("read");
    fs::write(
        &path,
        text.replace(
            "Line one",
            "Line one\n\nBob wrote this while Plec was closed",
        ),
    )
    .expect("write");

    let current = ada_space.get_object(idea.id.clone()).expect("Ada's idea");
    ada_space
        .update_object(
            idea.id.clone(),
            plec_ffi::ObjectPatch {
                title: None,
                changed_fields: Vec::new(),
                cleared_fields: Vec::new(),
                tags: None,
                body: Some(format!("Ada added a first line\n\n{}", current.body.trim())),
            },
            current.revision,
        )
        .expect("Ada edits");
    thread::sleep(Duration::from_millis(1500));
    eventually("Ada to sync", || ada_session.status() == SyncState::Synced);

    let reopened = Workspace::open(joined.clone(), Language::English, false).expect("reopen");
    let bob_again = bob.start(&reopened, Arc::new(Observer::default()));
    eventually("Bob to sync again", || {
        bob_again.status() == SyncState::Synced
    });
    thread::sleep(Duration::from_millis(1500));
    let on_disk = fs::read_to_string(&path).unwrap_or_default();
    assert!(
        on_disk.contains("Bob wrote this while Plec was closed"),
        "Bob's offline edit was lost"
    );
    assert!(
        on_disk.contains("Ada added a first line"),
        "Ada's edit did not arrive"
    );
    eventually("Bob's offline edit to reach Ada", || {
        ada_space
            .get_object(idea.id.clone())
            .is_ok_and(|detail| detail.body.contains("Bob wrote this while Plec was closed"))
    });
    ada_session.stop();
    bob_again.stop();
}
