use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, ErrorKind, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::protocol::{Message, RemoteUpdate, decode, encode};
use tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tungstenite::http::StatusCode;
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::{CloseFrame, WebSocketConfig};
use tungstenite::{Message as Frame, WebSocket, accept_hdr_with_config};

const POLL: Duration = Duration::from_millis(10);
const LARGEST_MESSAGE_BYTES: usize = 256 * 1024;
const LARGEST_FRAME_BYTES: usize = 1024 * 1024;
const LARGEST_UPDATE_BYTES: usize = LARGEST_FRAME_BYTES - 1024;
const LARGEST_DOC_ID_BYTES: usize = 512;

#[derive(Clone)]
struct Stored {
    seq: u64,
    space: String,
    doc_id: String,
    author: String,
    update: Vec<u8>,
}

struct Peer {
    connection: u64,
    space: String,
    client_id: Option<String>,
    outbox: Sender<Vec<u8>>,
}

struct Snapshot {
    space: String,
    doc_id: String,
    covers: u64,
    state: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Hello {
    pub client_id: String,
    pub last_seq: u64,
    pub streamed: u64,
}

#[derive(Default)]
struct Shared {
    next_seq: u64,
    stored: Vec<Stored>,
    compacted_before: HashMap<String, u64>,
    peers: Vec<Peer>,
    presence: HashMap<String, HashMap<String, Vec<u8>>>,
    reject_tokens: bool,
    lowest_token: u64,
    reject_members: bool,
    fail_uploads: bool,
    refuse_sync: bool,
    hide_authors: bool,
    rate_limited_pushes: u64,
    hellos: Vec<Hello>,
    state_requests: Vec<(String, String)>,
    kick_generation: u64,
    next_connection: u64,
    pushes: u64,
    blobs: HashMap<String, Vec<u8>>,
    uploads: u64,
    largest_update: usize,
    rejected_updates: u64,
    poisoned_docs: Vec<String>,
    poison_closes: u64,
    snapshots: Vec<Snapshot>,
    holding: HashSet<String>,
    held: HashMap<String, Vec<RemoteUpdate>>,
    accounts: Accounts,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FakeTeam {
    pub id: String,
    pub name: String,
    pub role: String,
}

struct FakeSpace {
    id: String,
    name: String,
    org_id: String,
    creator: String,
}

#[derive(Clone)]
struct FakeInvitation {
    id: String,
    org_id: String,
    team_name: String,
    email: String,
    role: String,
    inviter: String,
    created_at: u64,
    pending: bool,
}

#[derive(Default)]
struct Accounts {
    teams: HashMap<String, Vec<FakeTeam>>,
    spaces: Vec<FakeSpace>,
    used_refresh_tokens: HashSet<String>,
    signed_out: Vec<String>,
    created: usize,
    created_teams: usize,
    invitations: Vec<FakeInvitation>,
}

const ADMIN: &str = "org:admin";
const MEMBER: &str = "org:member";
const FIRST_INVITATION_TIME: u64 = 1_765_400_000_000;

impl Accounts {
    fn role_in(&self, user: &str, org_id: &str) -> Option<String> {
        self.teams
            .get(user)?
            .iter()
            .find(|team| team.id == org_id)
            .map(|team| team.role.clone())
    }

    fn is_admin(&self, user: &str, org_id: &str) -> bool {
        self.role_in(user, org_id).as_deref() == Some(ADMIN)
    }

    fn leave(&mut self, user: &str, org_id: &str) {
        if let Some(teams) = self.teams.get_mut(user) {
            teams.retain(|team| team.id != org_id);
        }
    }

    fn set_role(&mut self, user: &str, org_id: &str, role: &str) {
        for team in self.teams.get_mut(user).into_iter().flatten() {
            if team.id == org_id {
                role.clone_into(&mut team.role);
            }
        }
    }

    fn open_invitations(&self, user: &str) -> impl Iterator<Item = &FakeInvitation> {
        let email = email_of(user);
        self.invitations.iter().filter(move |invitation| {
            invitation.pending
                && invitation.email == email
                && self.role_in(user, &invitation.org_id).is_none()
        })
    }
}

fn email_of(user: &str) -> String {
    format!("{user}@example.com")
}

fn invitation_json(invitation: &FakeInvitation) -> serde_json::Value {
    serde_json::json!({
        "id": invitation.id,
        "team": { "id": invitation.org_id, "name": invitation.team_name },
        "email": invitation.email,
        "role": invitation.role,
        "inviter_name": invitation.inviter,
        "created_at": invitation.created_at,
    })
}

fn team_invitation_json(invitation: &FakeInvitation) -> serde_json::Value {
    serde_json::json!({
        "id": invitation.id,
        "email": invitation.email,
        "role": invitation.role,
        "created_at": invitation.created_at,
    })
}

fn requested_emails(request: &serde_json::Value) -> Option<Vec<String>> {
    let listed = request["emails"].as_array()?;
    if listed.is_empty() || listed.len() > 20 {
        return None;
    }
    let mut emails: Vec<String> = Vec::new();
    for entry in listed {
        let email = entry.as_str()?.trim().to_lowercase();
        let (local, domain) = email.split_once('@')?;
        if local.is_empty() || !domain.contains('.') || email.contains(char::is_whitespace) {
            return None;
        }
        if !emails.contains(&email) {
            emails.push(email);
        }
    }
    Some(emails)
}

fn requested_role(request: &serde_json::Value) -> Option<String> {
    match &request["role"] {
        serde_json::Value::Null => Some(MEMBER.to_owned()),
        serde_json::Value::String(role) if role == ADMIN || role == MEMBER => Some(role.clone()),
        _ => None,
    }
}

fn invite_reply(
    accounts: &mut Accounts,
    user: &str,
    org_id: &str,
    request: &serde_json::Value,
) -> (u16, serde_json::Value) {
    let (Some(emails), Some(role)) = (requested_emails(request), requested_role(request)) else {
        return (400, error_json("invalid invitation"));
    };
    if !accounts.is_admin(user, org_id) {
        return (403, error_json("only a team admin can do this"));
    }
    if let Some(email) = emails.iter().find(|email| {
        team_members(accounts, org_id)
            .iter()
            .any(|(member, _)| email_of(member) == **email)
    }) {
        return (409, error_json(&format!("{email} is already in this team")));
    }
    let team_name = accounts
        .teams
        .get(user)
        .and_then(|teams| teams.iter().find(|team| team.id == org_id))
        .map(|team| team.name.clone())
        .unwrap_or_default();
    let mut answered = Vec::new();
    for email in emails {
        let existing = accounts.invitations.iter().find(|invitation| {
            invitation.pending && invitation.org_id == org_id && invitation.email == email
        });
        let invitation = if let Some(existing) = existing {
            existing.clone()
        } else {
            let number = accounts.invitations.len() + 1;
            let created = FakeInvitation {
                id: format!("orginv_{number:06}"),
                org_id: org_id.to_owned(),
                team_name: team_name.clone(),
                email,
                role: role.clone(),
                inviter: capitalized(user),
                created_at: FIRST_INVITATION_TIME + number as u64,
                pending: true,
            };
            accounts.invitations.push(created.clone());
            created
        };
        answered.push(team_invitation_json(&invitation));
    }
    (200, serde_json::Value::Array(answered))
}

pub struct ServerState {
    shared: Mutex<Shared>,
}

impl Default for ServerState {
    fn default() -> Self {
        Self {
            shared: Mutex::new(Shared {
                largest_update: LARGEST_UPDATE_BYTES,
                ..Shared::default()
            }),
        }
    }
}

impl ServerState {
    fn lock(&self) -> MutexGuard<'_, Shared> {
        self.shared.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub struct FakeServer {
    pub port: u16,
    state: Arc<ServerState>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl FakeServer {
    pub fn start() -> Self {
        Self::start_on(0, Arc::new(ServerState::default()))
    }

    pub fn start_on(port: u16, state: Arc<ServerState>) -> Self {
        let listener = TcpListener::bind(("127.0.0.1", port)).expect("bind the fake server");
        listener
            .set_nonblocking(true)
            .expect("non-blocking listener");
        let port = listener.local_addr().expect("address").port();
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let state = state.clone();
            let stop = stop.clone();
            thread::spawn(move || accept_loop(&listener, &state, &stop, port))
        };
        Self {
            port,
            state,
            stop,
            thread: Some(thread),
        }
    }

    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    pub fn state(&self) -> Arc<ServerState> {
        self.state.clone()
    }

    pub fn stop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
        let mut shared = self.state.lock();
        shared.peers.clear();
        shared.presence.clear();
    }

    pub fn set_compacted_before(&self, space: &str, seq: u64) {
        self.state
            .lock()
            .compacted_before
            .insert(space.to_owned(), seq);
    }

    pub fn reject_tokens(&self, reject: bool) {
        self.state.lock().reject_tokens = reject;
    }

    pub fn reject_tokens_below(&self, generation: u64) {
        self.state.lock().lowest_token = generation;
    }

    pub fn reject_members(&self, reject: bool) {
        self.state.lock().reject_members = reject;
    }

    pub fn fail_uploads(&self, fail: bool) {
        self.state.lock().fail_uploads = fail;
    }

    pub fn refuse_sync(&self, refuse: bool) {
        self.state.lock().refuse_sync = refuse;
    }

    pub fn hide_authors(&self, hide: bool) {
        self.state.lock().hide_authors = hide;
    }

    pub fn rate_limit_next_pushes(&self, count: u64) {
        self.state.lock().rate_limited_pushes = count;
    }

    pub fn close_connections(&self) {
        let mut shared = self.state.lock();
        shared.kick_generation += 1;
        shared.peers.clear();
    }

    pub fn head_seq(&self, space: &str) -> u64 {
        head_seq(&self.state.lock(), space)
    }

    pub fn hellos(&self, client_id: &str) -> Vec<Hello> {
        self.state
            .lock()
            .hellos
            .iter()
            .filter(|hello| hello.client_id == client_id)
            .cloned()
            .collect()
    }

    pub fn state_requests(&self, client_id: &str) -> Vec<String> {
        self.state
            .lock()
            .state_requests
            .iter()
            .filter(|(client, _)| client == client_id)
            .map(|(_, doc_id)| doc_id.clone())
            .collect()
    }

    pub fn uploads(&self) -> u64 {
        self.state.lock().uploads
    }

    pub fn pushes(&self) -> u64 {
        self.state.lock().pushes
    }

    pub fn set_largest_update(&self, bytes: usize) {
        self.state.lock().largest_update = bytes;
    }

    pub fn rejected_updates(&self) -> u64 {
        self.state.lock().rejected_updates
    }

    pub fn compact_quietly(&self, space: &str, doc_id: &str) {
        let mut shared = self.state.lock();
        let mut parts: Vec<Vec<u8>> = shared
            .snapshots
            .iter()
            .filter(|snapshot| snapshot.space == space && snapshot.doc_id == doc_id)
            .map(|snapshot| snapshot.state.clone())
            .collect();
        let mut covers = 0;
        for stored in shared
            .stored
            .iter()
            .filter(|stored| stored.space == space && stored.doc_id == doc_id)
        {
            parts.push(stored.update.clone());
            covers = covers.max(stored.seq);
        }
        let state = yrs::merge_updates_v1(parts.iter().map(Vec::as_slice)).expect("merge");
        shared
            .stored
            .retain(|stored| !(stored.space == space && stored.doc_id == doc_id));
        shared
            .snapshots
            .retain(|snapshot| !(snapshot.space == space && snapshot.doc_id == doc_id));
        shared.snapshots.push(Snapshot {
            space: space.to_owned(),
            doc_id: doc_id.to_owned(),
            covers,
            state,
        });
    }

    pub fn restore_backup_at(&self, space: &str, seq: u64) {
        let mut shared = self.state.lock();
        shared
            .stored
            .retain(|stored| stored.space != space || stored.seq <= seq);
        shared.next_seq = shared
            .stored
            .iter()
            .map(|stored| stored.seq)
            .max()
            .unwrap_or(0);
    }

    pub fn hold_live_to(&self, client_id: &str) {
        self.state.lock().holding.insert(client_id.to_owned());
    }

    pub fn held_count(&self, client_id: &str) -> usize {
        self.state.lock().held.get(client_id).map_or(0, Vec::len)
    }

    pub fn release_live_to(&self, client_id: &str) {
        let mut shared = self.state.lock();
        shared.holding.remove(client_id);
        let mut held = shared.held.remove(client_id).unwrap_or_default();
        held.sort_by_key(|update| update.seq);
        let message = encode(&Message::Updates(held));
        for peer in shared
            .peers
            .iter()
            .filter(|peer| peer.client_id.as_deref() == Some(client_id))
        {
            let _ = peer.outbox.send(message.clone());
        }
    }

    pub fn fail_gap_read_for(&self, client_id: &str) {
        let mut shared = self.state.lock();
        shared.holding.remove(client_id);
        shared.held.remove(client_id);
        let failure = encode(&Message::Error {
            code: 5,
            message: "server error".to_owned(),
        });
        for peer in shared
            .peers
            .iter()
            .filter(|peer| peer.client_id.as_deref() == Some(client_id))
        {
            let _ = peer.outbox.send(failure.clone());
            let _ = peer.outbox.send(Vec::new());
        }
    }

    pub fn close_on_push_to(&self, doc_id: &str) {
        self.state.lock().poisoned_docs.push(doc_id.to_owned());
    }

    pub fn poison_closes(&self) -> u64 {
        self.state.lock().poison_closes
    }

    pub fn stored_doc_ids(&self, space: &str) -> Vec<String> {
        let mut ids: Vec<String> = self
            .state
            .lock()
            .stored
            .iter()
            .filter(|stored| stored.space == space)
            .map(|stored| stored.doc_id.clone())
            .collect();
        ids.sort();
        ids.dedup();
        ids
    }

    pub fn sign_in_code(user: &str) -> String {
        format!("code-{user}")
    }

    pub fn add_team(&self, user: &str, team: FakeTeam) {
        self.state
            .lock()
            .accounts
            .teams
            .entry(user.to_owned())
            .or_default()
            .push(team);
    }

    pub fn signed_out(&self) -> Vec<String> {
        self.state.lock().accounts.signed_out.clone()
    }

    pub fn space_ids(&self) -> Vec<String> {
        self.state
            .lock()
            .accounts
            .spaces
            .iter()
            .map(|space| space.id.clone())
            .collect()
    }

    pub fn stored_count(&self, space: &str) -> usize {
        self.state
            .lock()
            .stored
            .iter()
            .filter(|stored| stored.space == space)
            .count()
    }
}

impl Drop for FakeServer {
    fn drop(&mut self) {
        self.stop();
    }
}

fn head_seq(shared: &Shared, space: &str) -> u64 {
    shared
        .stored
        .iter()
        .filter(|stored| stored.space == space)
        .map(|stored| stored.seq)
        .chain(
            shared
                .snapshots
                .iter()
                .filter(|snapshot| snapshot.space == space)
                .map(|snapshot| snapshot.covers),
        )
        .max()
        .unwrap_or(0)
}

fn accept_loop(
    listener: &TcpListener,
    state: &Arc<ServerState>,
    stop: &Arc<AtomicBool>,
    port: u16,
) {
    let mut handlers: Vec<JoinHandle<()>> = Vec::new();
    while !stop.load(Ordering::SeqCst) {
        match listener.accept() {
            Ok((stream, _)) => {
                if stream.set_nonblocking(false).is_err() {
                    continue;
                }
                let state = state.clone();
                let stop = stop.clone();
                handlers.push(thread::spawn(move || {
                    if request_path(&stream).is_some_and(|path| path.starts_with("/api/sync")) {
                        if state.lock().refuse_sync {
                            return;
                        }
                        serve(stream, &state, &stop);
                    } else {
                        serve_http(stream, &state, port);
                    }
                }));
            }
            Err(error) if error.kind() == ErrorKind::WouldBlock => thread::sleep(POLL),
            Err(_) => thread::sleep(POLL),
        }
    }
    for handler in handlers {
        let _ = handler.join();
    }
}

fn user_of(authorization: Option<&str>, lowest: u64) -> Option<String> {
    let token = authorization?.strip_prefix("Bearer ")?;
    let rest = token.strip_prefix("token-")?;
    let (name, generation) = rest.split_once('-').unwrap_or((rest, "0"));
    let generation: u64 = generation.parse().unwrap_or(0);
    (generation >= lowest).then(|| name.to_owned())
}

fn space_of(request: &Request) -> Option<String> {
    request.uri().query()?.split('&').find_map(|pair| {
        pair.strip_prefix("space=")
            .map(str::to_owned)
            .filter(|space| !space.is_empty())
    })
}

fn rejection(status: StatusCode) -> ErrorResponse {
    let mut response = ErrorResponse::new(Some(status.to_string()));
    *response.status_mut() = status;
    response
}

fn request_path(stream: &TcpStream) -> Option<String> {
    let mut buffer = [0u8; 4096];
    let deadline = Instant::now() + Duration::from_secs(5);
    stream.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
    loop {
        let read = stream.peek(&mut buffer).ok()?;
        if let Some(end) = buffer[..read].windows(2).position(|pair| pair == b"\r\n") {
            let line = std::str::from_utf8(&buffer[..end]).ok()?;
            return line.split_whitespace().nth(1).map(str::to_owned);
        }
        if read == buffer.len() || Instant::now() > deadline {
            return None;
        }
        thread::sleep(POLL);
    }
}

fn respond(stream: &mut TcpStream, status: u16, content_type: &str, body: &[u8]) {
    let head = format!(
        "HTTP/1.1 {status} Fake\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(body);
    let _ = stream.flush();
}

fn serve_http(stream: TcpStream, state: &Arc<ServerState>, port: u16) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let Ok(clone) = stream.try_clone() else {
        return;
    };
    let mut reader = BufReader::new(clone);
    let mut request_line = String::new();
    if reader.read_line(&mut request_line).is_err() {
        return;
    }
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or_default().to_owned();
    let path = parts.next().unwrap_or_default().to_owned();
    let mut headers: HashMap<String, String> = HashMap::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).is_err() {
            return;
        }
        let line = line.trim_end();
        if line.is_empty() {
            break;
        }
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_lowercase(), value.trim().to_owned());
        }
    }
    let length: usize = headers
        .get("content-length")
        .and_then(|value| value.parse().ok())
        .unwrap_or(0);
    let mut body = vec![0u8; length];
    if reader.read_exact(&mut body).is_err() {
        return;
    }
    let mut stream = stream;
    let segments: Vec<&str> = path.trim_start_matches('/').split('/').collect();
    let lowest = state.lock().lowest_token;
    let authorized = user_of(headers.get("authorization").map(String::as_str), lowest).is_some();
    let stored_at = |sha: &str| format!("http://127.0.0.1:{port}/blob/{sha}");
    let caller = user_of(headers.get("authorization").map(String::as_str), lowest);
    if let Some((status, reply)) =
        account_reply(state, &method, &segments, caller.as_deref(), &body)
    {
        let reply = if status == 204 {
            Vec::new()
        } else {
            reply.to_string().into_bytes()
        };
        respond(&mut stream, status, "application/json", &reply);
        return;
    }
    match (method.as_str(), segments.as_slice()) {
        ("POST", ["api", "spaces", _, "attachments"])
            if authorized && state.lock().fail_uploads =>
        {
            respond(
                &mut stream,
                500,
                "application/json",
                br#"{"error":"storage is unavailable"}"#,
            );
        }
        ("POST", ["api", "spaces", _, "attachments"]) if authorized => {
            let request: serde_json::Value = serde_json::from_slice(&body).unwrap_or_default();
            let sha = request["sha256"].as_str().unwrap_or_default().to_owned();
            let exists = state.lock().blobs.contains_key(&sha);
            let reply = if exists {
                serde_json::json!({ "exists": true })
            } else {
                serde_json::json!({ "upload_url": stored_at(&sha) })
            };
            respond(
                &mut stream,
                200,
                "application/json",
                reply.to_string().as_bytes(),
            );
        }
        ("GET", ["api", "spaces", _, "attachments", sha]) if authorized => {
            if state.lock().blobs.contains_key(*sha) {
                let reply = serde_json::json!({ "url": stored_at(sha) });
                respond(
                    &mut stream,
                    200,
                    "application/json",
                    reply.to_string().as_bytes(),
                );
            } else {
                respond(
                    &mut stream,
                    404,
                    "application/json",
                    br#"{"error":"not found"}"#,
                );
            }
        }
        ("PUT", ["blob", sha]) => {
            let mut shared = state.lock();
            shared.uploads += 1;
            shared.blobs.insert((*sha).to_owned(), body);
            drop(shared);
            respond(&mut stream, 200, "application/json", b"{}");
        }
        ("GET", ["blob", sha]) => {
            let stored = state.lock().blobs.get(*sha).cloned();
            match stored {
                Some(stored) => respond(&mut stream, 200, "application/octet-stream", &stored),
                None => respond(
                    &mut stream,
                    404,
                    "application/json",
                    br#"{"error":"not found"}"#,
                ),
            }
        }
        (_, ["api", ..]) if !authorized => {
            respond(
                &mut stream,
                401,
                "application/json",
                br#"{"error":"unauthorized"}"#,
            );
        }
        _ => respond(
            &mut stream,
            404,
            "application/json",
            br#"{"error":"not found"}"#,
        ),
    }
}

fn capitalized(user: &str) -> String {
    let mut characters = user.chars();
    characters.next().map_or_else(String::new, |first| {
        first.to_uppercase().chain(characters).collect()
    })
}

fn user_json(user: &str) -> serde_json::Value {
    serde_json::json!({
        "id": user,
        "name": capitalized(user),
        "email": format!("{user}@example.com"),
        "image_url": null,
    })
}

fn team_json(team: &FakeTeam) -> serde_json::Value {
    serde_json::json!({ "id": team.id, "name": team.name, "role": team.role })
}

fn tokens_json(user: &str, generation: u64) -> serde_json::Value {
    serde_json::json!({
        "access_token": format!("token-{user}-{generation}"),
        "refresh_token": format!("refresh-{user}-{}", generation + 1),
        "user": user_json(user),
    })
}

fn error_json(message: &str) -> serde_json::Value {
    serde_json::json!({ "error": message })
}

fn space_json(space: &FakeSpace, team: &FakeTeam, members: usize) -> serde_json::Value {
    serde_json::json!({
        "id": space.id,
        "name": space.name,
        "team": team_json(team),
        "member_count": members,
    })
}

fn team_members(accounts: &Accounts, org_id: &str) -> Vec<(String, FakeTeam)> {
    let mut members: Vec<(String, FakeTeam)> = accounts
        .teams
        .iter()
        .filter_map(|(user, teams)| {
            teams
                .iter()
                .find(|team| team.id == org_id)
                .map(|team| (user.clone(), team.clone()))
        })
        .collect();
    members.sort_by(|first, second| first.0.cmp(&second.0));
    members
}

fn account_reply(
    state: &Arc<ServerState>,
    method: &str,
    segments: &[&str],
    caller: Option<&str>,
    body: &[u8],
) -> Option<(u16, serde_json::Value)> {
    let request: serde_json::Value = serde_json::from_slice(body).unwrap_or_default();
    let mut shared = state.lock();
    let accounts = &mut shared.accounts;
    let reply = match (method, segments, caller) {
        ("POST", ["api", "auth", "exchange"], _) => {
            match request["code"]
                .as_str()
                .and_then(|code| code.strip_prefix("code-"))
            {
                Some(user) if !user.is_empty() => (200, tokens_json(user, 0)),
                _ => (400, error_json("invalid code")),
            }
        }
        ("POST", ["api", "auth", "refresh"], _) => {
            let token = request["refresh_token"]
                .as_str()
                .unwrap_or_default()
                .to_owned();
            let parsed = token.strip_prefix("refresh-").and_then(|rest| {
                let (user, generation) = rest.rsplit_once('-')?;
                Some((user.to_owned(), generation.parse::<u64>().ok()?))
            });
            match parsed {
                Some((user, generation)) if accounts.used_refresh_tokens.insert(token) => {
                    (200, tokens_json(&user, generation))
                }
                _ => (401, error_json("unauthorized")),
            }
        }
        ("POST", ["api", "auth", "signout"], Some(user)) => {
            accounts.signed_out.push(user.to_owned());
            (200, serde_json::json!({}))
        }
        ("GET", ["api", "me"], Some(user)) => {
            let teams: Vec<serde_json::Value> = accounts
                .teams
                .get(user)
                .map(|teams| teams.iter().map(team_json).collect())
                .unwrap_or_default();
            (
                200,
                serde_json::json!({ "user": user_json(user), "teams": teams }),
            )
        }
        ("GET", ["api", "spaces"], Some(user)) => {
            let teams = accounts.teams.get(user).cloned().unwrap_or_default();
            let listed: Vec<serde_json::Value> = accounts
                .spaces
                .iter()
                .filter_map(|space| {
                    let team = teams.iter().find(|team| team.id == space.org_id)?;
                    let members = team_members(accounts, &space.org_id).len();
                    Some(space_json(space, team, members))
                })
                .collect();
            (200, serde_json::Value::Array(listed))
        }
        ("POST", ["api", "spaces"], Some(user)) => {
            let org_id = request["org_id"].as_str().unwrap_or_default();
            let name = request["name"].as_str().unwrap_or_default();
            let team = accounts
                .teams
                .get(user)
                .and_then(|teams| teams.iter().find(|team| team.id == org_id))
                .cloned();
            match team {
                Some(team) if !name.trim().is_empty() => {
                    accounts.created += 1;
                    let space = FakeSpace {
                        id: format!("5b0c8c8e-0000-4000-8000-{:012x}", accounts.created),
                        name: name.to_owned(),
                        org_id: org_id.to_owned(),
                        creator: user.to_owned(),
                    };
                    let members = team_members(accounts, org_id).len();
                    let reply = space_json(&space, &team, members);
                    accounts.spaces.push(space);
                    (200, reply)
                }
                Some(_) => (400, error_json("a name is required")),
                None => (403, error_json("not a member")),
            }
        }
        ("DELETE", ["api", "spaces", id], Some(user)) => {
            let found = accounts.spaces.iter().position(|space| {
                space.id == *id
                    && team_members(accounts, &space.org_id)
                        .iter()
                        .any(|(member, _)| member == user)
            });
            match found {
                Some(index) => {
                    let space = &accounts.spaces[index];
                    let admin = team_members(accounts, &space.org_id)
                        .iter()
                        .any(|(member, team)| member == user && team.role == "org:admin");
                    if space.creator == user || admin {
                        let removed = accounts.spaces.remove(index);
                        shared.stored.retain(|stored| stored.space != removed.id);
                        shared
                            .snapshots
                            .retain(|snapshot| snapshot.space != removed.id);
                        (204, serde_json::Value::Null)
                    } else {
                        (403, error_json("only the creator or an admin can delete"))
                    }
                }
                None => (404, error_json("not found")),
            }
        }
        ("GET", ["api", "spaces", id, "members"], Some(user)) => {
            match accounts.spaces.iter().find(|space| space.id == *id) {
                Some(space) => {
                    let members = team_members(accounts, &space.org_id);
                    if members.iter().any(|(member, _)| member == user) {
                        let listed: Vec<serde_json::Value> = members
                            .iter()
                            .map(|(member, team)| {
                                serde_json::json!({
                                    "user_id": member,
                                    "name": capitalized(member),
                                    "image_url": null,
                                    "role": team.role,
                                })
                            })
                            .collect();
                        (200, serde_json::Value::Array(listed))
                    } else {
                        (403, error_json("not a member"))
                    }
                }
                None => (404, error_json("not found")),
            }
        }
        ("POST", ["api", "teams"], Some(user)) => {
            let name = request["name"].as_str().unwrap_or_default().trim();
            if name.is_empty() || name.chars().count() > 100 {
                (400, error_json("a name is required"))
            } else {
                accounts.created_teams += 1;
                let team = FakeTeam {
                    id: format!("org_{:06}", accounts.created_teams),
                    name: name.to_owned(),
                    role: ADMIN.to_owned(),
                };
                accounts
                    .teams
                    .entry(user.to_owned())
                    .or_default()
                    .push(team.clone());
                (200, team_json(&team))
            }
        }
        ("GET", ["api", "invitations"], Some(user)) => (
            200,
            serde_json::Value::Array(
                accounts
                    .open_invitations(user)
                    .map(invitation_json)
                    .collect(),
            ),
        ),
        ("POST", ["api", "invitations", id, answer], Some(user))
            if *answer == "accept" || *answer == "decline" =>
        {
            let found = accounts
                .open_invitations(user)
                .find(|invitation| invitation.id == *id)
                .cloned();
            match found {
                None => (404, error_json("invitation not found")),
                Some(invitation) => {
                    for stored in &mut accounts.invitations {
                        if stored.id == invitation.id {
                            stored.pending = false;
                        }
                    }
                    if *answer == "accept" {
                        let team = FakeTeam {
                            id: invitation.org_id,
                            name: invitation.team_name,
                            role: invitation.role,
                        };
                        accounts
                            .teams
                            .entry(user.to_owned())
                            .or_default()
                            .push(team.clone());
                        (200, team_json(&team))
                    } else {
                        (204, serde_json::Value::Null)
                    }
                }
            }
        }
        ("GET", ["api", "teams", org, "members"], Some(user)) => {
            if accounts.role_in(user, org).is_none() {
                (403, error_json("not a member"))
            } else {
                let listed = team_members(accounts, org)
                    .iter()
                    .map(|(member, team)| {
                        serde_json::json!({
                            "user_id": member,
                            "name": capitalized(member),
                            "email": email_of(member),
                            "image_url": null,
                            "role": team.role,
                        })
                    })
                    .collect();
                (200, serde_json::Value::Array(listed))
            }
        }
        ("DELETE", ["api", "teams", org, "members", member], Some(user)) => {
            if !accounts.is_admin(user, org) {
                (403, error_json("only a team admin can do this"))
            } else if *member == user {
                (400, error_json("leave the team instead"))
            } else if accounts.role_in(member, org).is_none() {
                (404, error_json("not in the team"))
            } else {
                accounts.leave(member, org);
                (204, serde_json::Value::Null)
            }
        }
        ("POST", ["api", "teams", org, "leave"], Some(user)) => {
            if accounts.role_in(user, org).is_none() {
                (403, error_json("not a member"))
            } else {
                accounts.leave(user, org);
                let others = team_members(accounts, org);
                if others.is_empty() {
                    let removed: Vec<String> = accounts
                        .spaces
                        .iter()
                        .filter(|space| space.org_id == *org)
                        .map(|space| space.id.clone())
                        .collect();
                    accounts.spaces.retain(|space| space.org_id != *org);
                    accounts
                        .invitations
                        .retain(|invitation| invitation.org_id != *org);
                    shared
                        .stored
                        .retain(|stored| !removed.contains(&stored.space));
                    shared
                        .snapshots
                        .retain(|snapshot| !removed.contains(&snapshot.space));
                } else if !others.iter().any(|(_, team)| team.role == ADMIN) {
                    accounts.set_role(&others[0].0, org, ADMIN);
                }
                (204, serde_json::Value::Null)
            }
        }
        ("GET", ["api", "teams", org, "invitations"], Some(user)) => {
            if accounts.is_admin(user, org) {
                let listed = accounts
                    .invitations
                    .iter()
                    .filter(|invitation| invitation.pending && invitation.org_id == *org)
                    .map(team_invitation_json)
                    .collect();
                (200, serde_json::Value::Array(listed))
            } else {
                (403, error_json("only a team admin can do this"))
            }
        }
        ("POST", ["api", "teams", org, "invitations"], Some(user)) => {
            invite_reply(accounts, user, org, &request)
        }
        ("DELETE", ["api", "teams", org, "invitations", id], Some(user)) => {
            if !accounts.is_admin(user, org) {
                (403, error_json("only a team admin can do this"))
            } else if let Some(invitation) = accounts.invitations.iter_mut().find(|invitation| {
                invitation.pending && invitation.org_id == *org && invitation.id == *id
            }) {
                invitation.pending = false;
                (204, serde_json::Value::Null)
            } else {
                (404, error_json("invitation not found"))
            }
        }
        _ => return None,
    };
    Some(reply)
}

fn serve(stream: TcpStream, state: &Arc<ServerState>, stop: &Arc<AtomicBool>) {
    let _ = stream.set_nodelay(true);
    let _ = stream.set_nonblocking(false);
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let Ok(handle) = stream.try_clone() else {
        return;
    };
    let (reject, not_member, lowest) = {
        let shared = state.lock();
        (
            shared.reject_tokens,
            shared.reject_members,
            shared.lowest_token,
        )
    };
    let mut identity: Option<(Option<String>, String)> = None;
    let callback = |request: &Request, response: Response| {
        let authorization = request
            .headers()
            .get("authorization")
            .and_then(|value| value.to_str().ok());
        match space_of(request) {
            Some(space) => {
                let user = user_of(authorization, lowest).filter(|_| !reject);
                identity = Some((user, space));
                Ok(response)
            }
            None => Err(rejection(StatusCode::NOT_FOUND)),
        }
    };
    let config = WebSocketConfig::default()
        .max_message_size(Some(LARGEST_FRAME_BYTES))
        .max_frame_size(Some(LARGEST_FRAME_BYTES));
    let Ok(mut socket) = accept_hdr_with_config(stream, callback, Some(config)) else {
        return;
    };
    let Some((user, space)) = identity else {
        return;
    };
    let rejected = match &user {
        None => Some((1, "unauthorized")),
        Some(_) if not_member => Some((2, "not a member")),
        Some(_) => None,
    };
    if let Some((code, message)) = rejected {
        send(
            &mut socket,
            &Message::Error {
                code,
                message: message.to_owned(),
            },
        );
        close_with(&mut socket, CloseCode::Policy, message);
        return;
    }
    let Some(user) = user else {
        return;
    };
    let _ = handle.set_read_timeout(Some(POLL));
    let (outbox, inbox) = mpsc::channel::<Vec<u8>>();
    let (connection, generation) = {
        let mut shared = state.lock();
        shared.next_connection += 1;
        let connection = shared.next_connection;
        shared.peers.push(Peer {
            connection,
            space: space.clone(),
            client_id: None,
            outbox,
        });
        (connection, shared.kick_generation)
    };
    let mut client_id: Option<String> = None;
    run_connection(
        &mut socket,
        &inbox,
        state,
        stop,
        &Identity {
            user: &user,
            space: &space,
            connection,
            generation,
        },
        &mut client_id,
    );
    let _ = socket.close(None);
    let _ = socket.flush();
    let mut shared = state.lock();
    shared.peers.retain(|peer| peer.connection != connection);
    if let Some(client_id) = client_id {
        if let Some(presence) = shared.presence.get_mut(&space) {
            presence.remove(&client_id);
        }
        let gone = encode(&Message::Awareness {
            client_id,
            payload: Vec::new(),
        });
        for peer in shared.peers.iter().filter(|peer| peer.space == space) {
            let _ = peer.outbox.send(gone.clone());
        }
    }
}

struct Identity<'a> {
    user: &'a str,
    space: &'a str,
    connection: u64,
    generation: u64,
}

fn send(socket: &mut WebSocket<TcpStream>, message: &Message) -> bool {
    socket.send(Frame::Binary(encode(message).into())).is_ok()
}

fn close_with(socket: &mut WebSocket<TcpStream>, code: CloseCode, reason: &str) {
    let _ = socket.close(Some(CloseFrame {
        code,
        reason: reason.to_owned().into(),
    }));
    let _ = socket.flush();
    let deadline = Instant::now() + Duration::from_secs(2);
    while Instant::now() < deadline && socket.read().is_ok() {}
}

fn fail(socket: &mut WebSocket<TcpStream>, code: u64, message: &str) -> bool {
    send(
        socket,
        &Message::Error {
            code,
            message: message.to_owned(),
        },
    );
    close_with(socket, CloseCode::Protocol, message);
    false
}

pub fn is_uuid(text: &str) -> bool {
    let groups: Vec<&str> = text.split('-').collect();
    groups.len() == 5
        && groups.iter().zip([8, 4, 4, 4, 12]).all(|(group, length)| {
            group.len() == length && group.chars().all(|character| character.is_ascii_hexdigit())
        })
}

fn is_valid_doc_id(doc_id: &str) -> bool {
    if doc_id.len() >= LARGEST_DOC_ID_BYTES {
        return false;
    }
    if doc_id == "space" {
        return true;
    }
    if let Some(id) = doc_id.strip_prefix("o:") {
        return is_uuid(id);
    }
    doc_id.strip_prefix("b:").is_some_and(|id| !id.is_empty())
}

fn is_valid_update(update: &[u8]) -> bool {
    !update.is_empty()
        && yrs::merge_updates_v1([update]).is_ok()
        && yrs::encode_state_vector_from_update_v1(update).is_ok()
}

fn run_connection(
    socket: &mut WebSocket<TcpStream>,
    inbox: &Receiver<Vec<u8>>,
    state: &Arc<ServerState>,
    stop: &Arc<AtomicBool>,
    identity: &Identity<'_>,
    client_id: &mut Option<String>,
) {
    loop {
        if stop.load(Ordering::SeqCst) || state.lock().kick_generation != identity.generation {
            return;
        }
        match socket.read() {
            Ok(Frame::Binary(bytes)) => {
                let Ok(message) = decode(&bytes) else {
                    return;
                };
                if !handle(socket, state, identity, client_id, message) {
                    return;
                }
            }
            Ok(Frame::Close(_)) => return,
            Ok(_) => {}
            Err(tungstenite::Error::Io(error))
                if matches!(error.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {}
            Err(tungstenite::Error::Capacity(_)) => {
                close_with(socket, CloseCode::Size, "message too big");
                return;
            }
            Err(_) => return,
        }
        while let Ok(bytes) = inbox.try_recv() {
            if bytes.is_empty() {
                close_with(socket, CloseCode::Error, "server error");
                return;
            }
            if socket.send(Frame::Binary(bytes.into())).is_err() {
                return;
            }
        }
    }
}

fn handle(
    socket: &mut WebSocket<TcpStream>,
    state: &Arc<ServerState>,
    identity: &Identity<'_>,
    client_id: &mut Option<String>,
    message: Message,
) -> bool {
    match message {
        Message::Hello {
            last_seq,
            client_id: hello_client,
            protocol,
        } => {
            if protocol != 1 {
                send(
                    socket,
                    &Message::Error {
                        code: 6,
                        message: "protocol version unsupported".to_owned(),
                    },
                );
                return false;
            }
            *client_id = Some(hello_client.clone());
            let (welcome, batches, presence) =
                {
                    let mut shared = state.lock();
                    for peer in shared
                        .peers
                        .iter_mut()
                        .filter(|peer| peer.connection == identity.connection)
                    {
                        peer.client_id = Some(hello_client.clone());
                    }
                    let head = head_seq(&shared, identity.space);
                    let compacted = if last_seq > head {
                        last_seq + 1
                    } else {
                        shared
                            .compacted_before
                            .get(identity.space)
                            .copied()
                            .unwrap_or(0)
                    };
                    let hide_authors = shared.hide_authors;
                    let mut batches: Vec<Vec<RemoteUpdate>> = Vec::new();
                    let mut streamed = 0u64;
                    if last_seq >= compacted {
                        let mut batch: Vec<RemoteUpdate> = Vec::new();
                        let mut batch_bytes = 0usize;
                        for stored in shared.stored.iter().filter(|stored| {
                            stored.space == identity.space && stored.seq > last_seq
                        }) {
                            let size = stored.update.len() + stored.doc_id.len() + 32;
                            if !batch.is_empty() && batch_bytes + size > LARGEST_MESSAGE_BYTES {
                                batches.push(std::mem::take(&mut batch));
                                batch_bytes = 0;
                            }
                            batch_bytes += size;
                            streamed += 1;
                            batch.push(RemoteUpdate {
                                seq: stored.seq,
                                doc_id: stored.doc_id.clone(),
                                author_user_id: if hide_authors {
                                    String::new()
                                } else {
                                    stored.author.clone()
                                },
                                update: stored.update.clone(),
                            });
                        }
                        if !batch.is_empty() {
                            batches.push(batch);
                        }
                        for snapshot in shared.snapshots.iter().filter(|snapshot| {
                            snapshot.space == identity.space && snapshot.covers > last_seq
                        }) {
                            batches.push(vec![RemoteUpdate {
                                seq: 0,
                                doc_id: snapshot.doc_id.clone(),
                                author_user_id: String::new(),
                                update: snapshot.state.clone(),
                            }]);
                        }
                    }
                    shared.hellos.push(Hello {
                        client_id: hello_client.clone(),
                        last_seq,
                        streamed,
                    });
                    let presence: Vec<(String, Vec<u8>)> = shared
                        .presence
                        .get(identity.space)
                        .map(|known| {
                            known
                                .iter()
                                .filter(|(client, _)| **client != hello_client)
                                .map(|(client, payload)| (client.clone(), payload.clone()))
                                .collect()
                        })
                        .unwrap_or_default();
                    (
                        Message::Welcome {
                            head_seq: head,
                            compacted_before: compacted,
                        },
                        batches,
                        presence,
                    )
                };
            if !send(socket, &welcome) {
                return false;
            }
            for batch in batches {
                if !send(socket, &Message::Updates(batch)) {
                    return false;
                }
            }
            presence.into_iter().all(|(client, payload)| {
                send(
                    socket,
                    &Message::Awareness {
                        client_id: client,
                        payload,
                    },
                )
            })
        }
        Message::Push {
            request_id,
            doc_id,
            update,
        } => {
            if !is_valid_doc_id(&doc_id) {
                return fail(socket, 6, "invalid doc id");
            }
            let poisoned = {
                let mut shared = state.lock();
                let poisoned = shared.poisoned_docs.contains(&doc_id);
                if poisoned {
                    shared.poison_closes += 1;
                }
                poisoned
            };
            if poisoned {
                close_with(socket, CloseCode::Size, "message too big");
                return false;
            }
            if update.len() > state.lock().largest_update {
                return send(
                    socket,
                    &Message::Error {
                        code: 4,
                        message: "payload too large".to_owned(),
                    },
                );
            }
            if !is_valid_update(&update) {
                state.lock().rejected_updates += 1;
                return send(
                    socket,
                    &Message::Error {
                        code: 6,
                        message: "invalid update".to_owned(),
                    },
                );
            }
            let seq = {
                let mut shared = state.lock();
                if shared.rate_limited_pushes > 0 {
                    shared.rate_limited_pushes -= 1;
                    drop(shared);
                    return send(
                        socket,
                        &Message::Error {
                            code: 5,
                            message: "rate limited".to_owned(),
                        },
                    );
                }
                shared.next_seq += 1;
                shared.pushes += 1;
                let seq = shared.next_seq;
                shared.stored.push(Stored {
                    seq,
                    space: identity.space.to_owned(),
                    doc_id: doc_id.clone(),
                    author: identity.user.to_owned(),
                    update: update.clone(),
                });
                let author = if shared.hide_authors {
                    String::new()
                } else {
                    identity.user.to_owned()
                };
                let entry = RemoteUpdate {
                    seq,
                    doc_id,
                    author_user_id: author,
                    update,
                };
                let broadcast = encode(&Message::Updates(vec![entry.clone()]));
                let mut held: Vec<String> = Vec::new();
                for peer in shared.peers.iter().filter(|peer| {
                    peer.space == identity.space && peer.connection != identity.connection
                }) {
                    match &peer.client_id {
                        Some(client) if shared.holding.contains(client) => {
                            held.push(client.clone());
                        }
                        _ => {
                            let _ = peer.outbox.send(broadcast.clone());
                        }
                    }
                }
                for client in held {
                    shared.held.entry(client).or_default().push(entry.clone());
                }
                seq
            };
            send(socket, &Message::Ack { request_id, seq })
        }
        Message::StateRequest {
            doc_id,
            state_vector,
        } => {
            if !is_valid_doc_id(&doc_id) {
                return fail(socket, 6, "invalid doc id");
            }
            let (seq, updates) = {
                let mut shared = state.lock();
                if let Some(client) = client_id.clone() {
                    shared.state_requests.push((client, doc_id.clone()));
                }
                let updates: Vec<Vec<u8>> = shared
                    .snapshots
                    .iter()
                    .filter(|snapshot| {
                        snapshot.space == identity.space && snapshot.doc_id == doc_id
                    })
                    .map(|snapshot| snapshot.state.clone())
                    .chain(
                        shared
                            .stored
                            .iter()
                            .filter(|stored| {
                                stored.space == identity.space && stored.doc_id == doc_id
                            })
                            .map(|stored| stored.update.clone()),
                    )
                    .collect();
                (head_seq(&shared, identity.space), updates)
            };
            let merged = if updates.is_empty() {
                vec![0, 0]
            } else {
                yrs::merge_updates_v1(updates.iter().map(Vec::as_slice)).expect("merge")
            };
            let diff = yrs::diff_updates_v1(&merged, &state_vector).expect("diff");
            send(
                socket,
                &Message::State {
                    doc_id,
                    seq,
                    update: diff,
                },
            )
        }
        Message::Awareness {
            client_id: sender,
            payload,
        } => {
            let mut shared = state.lock();
            let presence = shared
                .presence
                .entry(identity.space.to_owned())
                .or_default();
            if payload.is_empty() {
                presence.remove(&sender);
            } else {
                presence.insert(sender.clone(), payload.clone());
            }
            let relayed = encode(&Message::Awareness {
                client_id: sender,
                payload,
            });
            for peer in shared.peers.iter().filter(|peer| {
                peer.space == identity.space && peer.connection != identity.connection
            }) {
                let _ = peer.outbox.send(relayed.clone());
            }
            true
        }
        Message::Welcome { .. }
        | Message::Updates(_)
        | Message::Ack { .. }
        | Message::State { .. }
        | Message::Error { .. } => {
            send(
                socket,
                &Message::Error {
                    code: 6,
                    message: "unexpected message".to_owned(),
                },
            );
            false
        }
    }
}
