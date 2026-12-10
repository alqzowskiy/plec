use std::collections::hash_map::RandomState;
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::hash::{BuildHasher, Hasher};
use std::io::ErrorKind;
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, TryRecvError};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use rustls_platform_verifier::BuilderVerifierExt;
use serde::{Deserialize, Serialize};
use tungstenite::client::IntoClientRequest;
use tungstenite::handshake::client::Request;
use tungstenite::http::Uri;
use tungstenite::stream::MaybeTlsStream;
use tungstenite::{ClientRequestBuilder, Connector, HandshakeError, WebSocket};

use crate::SyncError;
use crate::doc::{SPACE_DOC, canonical_doc_id, is_valid_doc_id};
use crate::protocol::{Message, PROTOCOL_VERSION, RemoteUpdate, decode, encode};
use crate::session::{Presence, SessionObserver, SharedTokens, StatusCell, WorkerEvent};
use crate::store::{PendingEntry, SyncStore};

pub const SIGN_IN_AGAIN: &str = "Sign in again";
pub const NOT_SHARED: &str = "This space is no longer shared with you";
pub const NOT_FOUND: &str = "This space was not found on the server";
pub const UPDATE_PLEC: &str = "Update Plec to keep syncing";

const POLL_INTERVAL: Duration = Duration::from_millis(20);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
const WRITE_TIMEOUT: Duration = Duration::from_secs(20);
const WELCOME_TIMEOUT: Duration = Duration::from_secs(15);
const REPLY_TIMEOUT: Duration = Duration::from_secs(30);
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(15);
const PRESENCE_LIFETIME: Duration = Duration::from_secs(45);
const FIRST_BACKOFF: Duration = Duration::from_millis(500);
const LONGEST_BACKOFF: Duration = Duration::from_secs(30);
const STABLE_CONNECTION: Duration = Duration::from_secs(30);
const BACKLOG_QUIET: Duration = Duration::from_secs(2);
const REPAIRED_SEQ: u64 = 0;
const FIRST_RETRY_DELAY: Duration = Duration::from_secs(1);
const PUSH_BURST: f64 = 40.0;
const PUSHES_PER_SECOND: f64 = 18.0;
const ACKS_PER_WRITE: usize = 64;
const ERROR_UNAUTHORIZED: u64 = 1;
const ERROR_NOT_MEMBER: u64 = 2;
const ERROR_NOT_FOUND: u64 = 3;
const ERROR_TOO_LARGE: u64 = 4;
const ERROR_SERVER: u64 = 5;
const ERROR_PROTOCOL: u64 = 6;
const RATE_LIMITED: &str = "rate limited";
const LARGEST_FRAME_BYTES: usize = 1024 * 1024;
const LARGEST_UPDATE_BYTES: usize = LARGEST_FRAME_BYTES - 1024;
const STRIKES_BEFORE_QUARANTINE: u32 = 2;
const REJECTING_CLOSE_CODES: [u16; 5] = [1002, 1003, 1007, 1008, 1009];
const TOO_LARGE: &str = "the server rejected this change as too large";
const INVALID: &str = "the server rejected this change as invalid";
const CLOSED: &str = "the server closed the connection on this change";
const INVALID_DOCUMENT: &str = "this change names a document the server does not accept";

type Socket = WebSocket<MaybeTlsStream<TcpStream>>;

pub(crate) enum ClientCommand {
    Push {
        request_id: u64,
        doc_id: String,
        update: Vec<u8>,
    },
    Viewing(Option<String>),
    Editing(bool),
    Stop,
}

const ONLINE: &str = "online";
const EDITING: &str = "editing";

enum Outcome {
    Stopped,
    Disconnected,
    Unauthorized,
    Fatal(&'static str),
}

#[derive(Default)]
struct OwnPushes {
    seqs: HashSet<u64>,
}

impl OwnPushes {
    fn acknowledged(&mut self, seq: u64) {
        self.seqs.insert(seq);
    }

    fn is_own(&self, seq: u64) -> bool {
        self.seqs.contains(&seq)
    }

    fn passed(&mut self, cursor: u64) {
        self.seqs.retain(|seq| *seq > cursor);
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.seqs.len()
    }
}

enum Sent {
    Push(PendingEntry),
    State,
}

enum Phase {
    AwaitingWelcome,
    Streaming { head_seq: u64 },
    AwaitingSpaceState,
    AwaitingDocStates(HashSet<String>),
    CaughtUp,
}

impl Phase {
    fn is_welcomed(&self) -> bool {
        !matches!(self, Phase::AwaitingWelcome)
    }

    fn is_fetching_states(&self) -> bool {
        matches!(
            self,
            Phase::AwaitingSpaceState | Phase::AwaitingDocStates(_)
        )
    }
}

#[derive(Serialize, Deserialize)]
struct AwarenessUser {
    id: String,
    name: String,
    color: String,
}

#[derive(Serialize, Deserialize)]
struct AwarenessPayload {
    user: AwarenessUser,
    object: Option<String>,
    state: String,
}

pub(crate) struct ClientContext {
    pub url: String,
    pub client_id: String,
    pub me: Presence,
    pub tokens: Arc<SharedTokens>,
    pub observer: Arc<dyn SessionObserver>,
    pub store: SyncStore,
    pub worker: Sender<WorkerEvent>,
    pub commands: Receiver<ClientCommand>,
    pub status: Arc<StatusCell>,
    pub names: Arc<Mutex<HashMap<String, String>>>,
    pub alive: Arc<AtomicBool>,
}

struct Client {
    context: ClientContext,
    others: BTreeMap<String, (Presence, Instant)>,
    own: OwnPushes,
    backoff: Duration,
    refreshed: bool,
    generation: u64,
    strikes: HashMap<u64, u32>,
    suspect: Option<u64>,
}

struct Connection {
    phase: Phase,
    last_seq: u64,
    max_seen: u64,
    max_live: u64,
    max_state_seq: u64,
    acks: Vec<u64>,
    outbox: VecDeque<PendingEntry>,
    queued: HashSet<u64>,
    in_flight: VecDeque<Sent>,
    deferred: Vec<PendingEntry>,
    rejected: bool,
    restored: bool,
    close_code: Option<u16>,
    allowance: f64,
    refilled: Instant,
    last_heartbeat: Instant,
    welcome_deadline: Instant,
    welcomed_at: Option<Instant>,
    last_backlog: Instant,
    retry_at: Option<Instant>,
    retry_delay: Duration,
}

impl Connection {
    fn new(last_seq: u64) -> Self {
        let now = Instant::now();
        Self {
            phase: Phase::AwaitingWelcome,
            last_seq,
            max_seen: last_seq,
            max_live: 0,
            max_state_seq: 0,
            acks: Vec::new(),
            outbox: VecDeque::new(),
            queued: HashSet::new(),
            in_flight: VecDeque::new(),
            deferred: Vec::new(),
            rejected: false,
            restored: false,
            close_code: None,
            allowance: PUSH_BURST,
            refilled: now,
            last_heartbeat: now,
            welcome_deadline: now + WELCOME_TIMEOUT,
            welcomed_at: None,
            last_backlog: now,
            retry_at: None,
            retry_delay: FIRST_RETRY_DELAY,
        }
    }

    fn enqueue(&mut self, entry: PendingEntry) {
        if !self.is_in_flight(entry.0) && self.queued.insert(entry.0) {
            self.outbox.push_back(entry);
        }
    }

    fn is_in_flight(&self, request_id: u64) -> bool {
        self.in_flight
            .iter()
            .any(|sent| matches!(sent, Sent::Push(entry) if entry.0 == request_id))
    }

    fn first_push_in_flight(&self) -> Option<PendingEntry> {
        self.in_flight.iter().find_map(|sent| match sent {
            Sent::Push(entry) => Some(entry.clone()),
            Sent::State => None,
        })
    }

    fn take_in_flight(&mut self, wanted: impl Fn(&Sent) -> bool) -> Option<Sent> {
        let position = self.in_flight.iter().position(wanted)?;
        self.in_flight.remove(position)
    }

    fn forget(&mut self, request_id: u64) {
        self.outbox.retain(|entry| entry.0 != request_id);
        self.queued.remove(&request_id);
        self.deferred.retain(|entry| entry.0 != request_id);
    }

    fn refill(&mut self) {
        let now = Instant::now();
        let earned = now.duration_since(self.refilled).as_secs_f64() * PUSHES_PER_SECOND;
        self.allowance = (self.allowance + earned).min(PUSH_BURST);
        self.refilled = now;
    }

    fn was_stable(&self) -> bool {
        self.welcomed_at
            .is_some_and(|welcomed| welcomed.elapsed() >= STABLE_CONNECTION)
    }
}

pub(crate) fn sync_url(server: &str, space_id: &str) -> Result<String, SyncError> {
    let server = server.trim().trim_end_matches('/');
    let (scheme, rest) = [
        ("https://", "wss"),
        ("http://", "ws"),
        ("wss://", "wss"),
        ("ws://", "ws"),
    ]
    .iter()
    .find_map(|(prefix, scheme)| server.strip_prefix(prefix).map(|rest| (*scheme, rest)))
    .ok_or_else(|| SyncError::Network(format!("'{server}' is not an http or https address")))?;
    Ok(format!(
        "{scheme}://{rest}/api/sync?space={}",
        encode_component(space_id)
    ))
}

pub(crate) fn encode_component(text: &str) -> String {
    text.bytes()
        .map(|byte| match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                char::from(byte).to_string()
            }
            other => format!("%{other:02X}"),
        })
        .collect()
}

fn tls_config() -> Result<Arc<rustls::ClientConfig>, String> {
    static CONFIG: OnceLock<Result<Arc<rustls::ClientConfig>, String>> = OnceLock::new();
    CONFIG
        .get_or_init(|| {
            let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
            rustls::ClientConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .and_then(|builder| builder.with_platform_verifier())
                .map(|builder| Arc::new(builder.with_no_client_auth()))
                .map_err(|error| error.to_string())
        })
        .clone()
}

fn jittered(duration: Duration) -> Duration {
    let mut hasher = RandomState::new().build_hasher();
    hasher.write_u32(std::process::id());
    let fraction = (hasher.finish() % 10_000) as f64 / 10_000.0;
    duration.mul_f64(1.0 + fraction * 0.2)
}

fn is_timeout(error: &std::io::Error) -> bool {
    matches!(error.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut)
}

enum ConnectFailure {
    Unauthorized,
    Fatal(&'static str),
    Network,
}

fn open_socket(url: &str, token: &str) -> Result<Socket, ConnectFailure> {
    let uri: Uri = url.parse().map_err(|_| ConnectFailure::Network)?;
    let secure = uri.scheme_str() == Some("wss");
    let host = uri.host().ok_or(ConnectFailure::Network)?.to_owned();
    let port = uri.port_u16().unwrap_or(if secure { 443 } else { 80 });
    let addresses = (host.as_str(), port)
        .to_socket_addrs()
        .map_err(|_| ConnectFailure::Network)?;
    let stream = addresses
        .into_iter()
        .find_map(|address| TcpStream::connect_timeout(&address, CONNECT_TIMEOUT).ok())
        .ok_or(ConnectFailure::Network)?;
    let _ = stream.set_nodelay(true);
    stream
        .set_read_timeout(Some(HANDSHAKE_TIMEOUT))
        .and_then(|()| stream.set_write_timeout(Some(WRITE_TIMEOUT)))
        .map_err(|_| ConnectFailure::Network)?;
    let handle = stream.try_clone().map_err(|_| ConnectFailure::Network)?;
    let request: Request = ClientRequestBuilder::new(uri)
        .with_header("Authorization", format!("Bearer {token}"))
        .into_client_request()
        .map_err(|_| ConnectFailure::Network)?;
    let connector = if secure {
        Connector::Rustls(tls_config().map_err(|_| ConnectFailure::Network)?)
    } else {
        Connector::Plain
    };
    match tungstenite::client_tls_with_config(request, stream, None, Some(connector)) {
        Ok((socket, _)) => {
            handle
                .set_read_timeout(Some(POLL_INTERVAL))
                .map_err(|_| ConnectFailure::Network)?;
            Ok(socket)
        }
        Err(HandshakeError::Failure(tungstenite::Error::Http(response))) => {
            match response.status().as_u16() {
                401 => Err(ConnectFailure::Unauthorized),
                403 => Err(ConnectFailure::Fatal(NOT_SHARED)),
                404 => Err(ConnectFailure::Fatal(NOT_FOUND)),
                _ => Err(ConnectFailure::Network),
            }
        }
        Err(_) => Err(ConnectFailure::Network),
    }
}

fn send(socket: &mut Socket, message: &Message) -> bool {
    socket
        .send(tungstenite::Message::Binary(encode(message).into()))
        .is_ok()
}

fn refusal(push: &Message) -> Option<&'static str> {
    let Message::Push { doc_id, update, .. } = push else {
        return None;
    };
    if !is_valid_doc_id(doc_id) {
        return Some(INVALID_DOCUMENT);
    }
    let frame = encode(push).len();
    (update.len() > LARGEST_UPDATE_BYTES || frame > LARGEST_FRAME_BYTES).then_some(TOO_LARGE)
}

fn request_state(
    socket: &mut Socket,
    connection: &mut Connection,
    doc_id: String,
    state_vector: Vec<u8>,
) -> bool {
    connection.in_flight.push_back(Sent::State);
    send(
        socket,
        &Message::StateRequest {
            doc_id,
            state_vector,
        },
    )
}

pub(crate) fn run(context: ClientContext) {
    let mut client = Client {
        context,
        others: BTreeMap::new(),
        own: OwnPushes::default(),
        backoff: FIRST_BACKOFF,
        refreshed: false,
        generation: 0,
        strikes: HashMap::new(),
        suspect: None,
    };
    client.publish_presence();
    client.run();
}

impl Client {
    fn run(&mut self) {
        loop {
            self.context.status.update(|state| state.connecting());
            let outcome = match self.context.tokens.access() {
                Ok((token, generation)) => {
                    self.generation = generation;
                    self.connect(&token)
                }
                Err(SyncError::Unauthorized) => Outcome::Unauthorized,
                Err(_) => Outcome::Disconnected,
            };
            self.others.clear();
            self.publish_presence();
            match outcome {
                Outcome::Stopped => return,
                Outcome::Unauthorized if !self.refreshed => {
                    self.refreshed = true;
                    match self.context.tokens.refresh(self.generation) {
                        Ok(_) => {}
                        Err(SyncError::Unauthorized) => {
                            self.fail(SIGN_IN_AGAIN);
                            return;
                        }
                        Err(_) => {
                            self.refreshed = false;
                            self.context.status.update(|state| state.offline());
                            if !self.wait(jittered(self.backoff)) {
                                return;
                            }
                            self.backoff = (self.backoff * 2).min(LONGEST_BACKOFF);
                        }
                    }
                }
                Outcome::Unauthorized => {
                    self.fail(SIGN_IN_AGAIN);
                    return;
                }
                Outcome::Fatal(message) => {
                    self.fail(message);
                    return;
                }
                Outcome::Disconnected => {
                    self.context.status.update(|state| state.offline());
                    if !self.wait(jittered(self.backoff)) {
                        return;
                    }
                    self.backoff = (self.backoff * 2).min(LONGEST_BACKOFF);
                }
            }
        }
    }

    fn connect(&mut self, token: &str) -> Outcome {
        match open_socket(&self.context.url, token) {
            Ok(mut socket) => {
                let mut connection = Connection::new(self.context.store.last_seq().unwrap_or(0));
                self.own.passed(connection.last_seq);
                let outcome = self.serve(&mut socket, &mut connection);
                self.flush_acks(&mut connection);
                self.judge_close(&connection);
                if connection.was_stable() {
                    self.backoff = FIRST_BACKOFF;
                }
                let _ = socket.close(None);
                let _ = socket.flush();
                outcome
            }
            Err(ConnectFailure::Unauthorized) => Outcome::Unauthorized,
            Err(ConnectFailure::Fatal(message)) => Outcome::Fatal(message),
            Err(ConnectFailure::Network) => Outcome::Disconnected,
        }
    }

    fn judge_close(&mut self, connection: &Connection) {
        if connection.rejected {
            return;
        }
        let Some(code) = connection.close_code else {
            return;
        };
        if !REJECTING_CLOSE_CODES.contains(&code) {
            return;
        }
        let Some(entry) = connection.first_push_in_flight() else {
            return;
        };
        let request_id = entry.0;
        if !self.strike(None, entry, CLOSED) {
            self.suspect = Some(request_id);
        }
    }

    fn strike(
        &mut self,
        connection: Option<&mut Connection>,
        entry: PendingEntry,
        reason: &str,
    ) -> bool {
        let strikes = self.strikes.entry(entry.0).or_insert(0);
        *strikes += 1;
        if *strikes < STRIKES_BEFORE_QUARANTINE {
            if let Some(connection) = connection {
                connection.enqueue(entry);
            }
            return false;
        }
        self.quarantine(connection, entry, reason);
        true
    }

    fn quarantine(
        &mut self,
        connection: Option<&mut Connection>,
        entry: PendingEntry,
        reason: &str,
    ) {
        let request_id = entry.0;
        let _ = self.context.store.quarantine(&entry);
        if let Some(connection) = connection {
            connection.forget(request_id);
        }
        self.strikes.remove(&request_id);
        if self.suspect == Some(request_id) {
            self.suspect = None;
        }
        self.context
            .status
            .update(|state| state.acknowledged(request_id));
        if !self.context.alive.load(Ordering::SeqCst) {
            return;
        }
        self.context.observer.problems_reported(vec![format!(
            "{}: {reason}, so it was set aside in .plec/sync/quarantine.log",
            entry.1
        )]);
    }

    fn fail(&self, message: &str) {
        let message = message.to_owned();
        self.context.status.update(move |state| state.fail(message));
    }

    fn wait(&mut self, duration: Duration) -> bool {
        let deadline = Instant::now() + duration;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return true;
            }
            match self.context.commands.recv_timeout(remaining) {
                Ok(ClientCommand::Stop) | Err(RecvTimeoutError::Disconnected) => return false,
                Ok(ClientCommand::Viewing(object_id)) => {
                    self.view(object_id);
                    self.publish_presence();
                }
                Ok(ClientCommand::Editing(editing)) => {
                    self.context.me.editing = editing;
                    self.publish_presence();
                }
                Ok(ClientCommand::Push { .. }) => {}
                Err(RecvTimeoutError::Timeout) => return true,
            }
        }
    }

    fn me_payload(&self) -> Vec<u8> {
        let payload = AwarenessPayload {
            user: AwarenessUser {
                id: self.context.me.user_id.clone(),
                name: self.context.me.name.clone(),
                color: self.context.me.color.clone(),
            },
            object: self.context.me.object_id.clone(),
            state: if self.context.me.editing {
                EDITING
            } else {
                ONLINE
            }
            .to_owned(),
        };
        serde_json::to_vec(&payload).unwrap_or_default()
    }

    fn view(&mut self, object_id: Option<String>) {
        self.context.me.object_id = object_id;
        self.context.me.editing = false;
    }

    fn send_awareness(&self, socket: &mut Socket) -> bool {
        send(
            socket,
            &Message::Awareness {
                client_id: self.context.client_id.clone(),
                payload: self.me_payload(),
            },
        )
    }

    fn publish_presence(&self) {
        if !self.context.alive.load(Ordering::SeqCst) {
            return;
        }
        let mut members: Vec<Presence> = std::iter::once(self.context.me.clone())
            .chain(self.others.values().map(|(presence, _)| presence.clone()))
            .collect();
        members.sort_by(|first, second| {
            (first.name.to_lowercase(), &first.client_id)
                .cmp(&(second.name.to_lowercase(), &second.client_id))
        });
        self.context.observer.presence_changed(members);
    }

    fn receive_awareness(&mut self, client_id: String, payload: &[u8]) {
        if client_id == self.context.client_id {
            return;
        }
        if payload.is_empty() {
            if self.others.remove(&client_id).is_some() {
                self.publish_presence();
            }
            return;
        }
        let Ok(parsed) = serde_json::from_slice::<AwarenessPayload>(payload) else {
            return;
        };
        self.context
            .names
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(parsed.user.id.clone(), parsed.user.name.clone());
        let presence = Presence {
            client_id: client_id.clone(),
            user_id: parsed.user.id,
            name: parsed.user.name,
            color: parsed.user.color,
            object_id: parsed.object,
            editing: parsed.state == EDITING,
        };
        let changed = self
            .others
            .get(&client_id)
            .is_none_or(|(known, _)| *known != presence);
        self.others.insert(client_id, (presence, Instant::now()));
        if changed {
            self.publish_presence();
        }
    }

    fn prune_presence(&mut self) {
        let before = self.others.len();
        self.others
            .retain(|_, (_, seen)| seen.elapsed() < PRESENCE_LIFETIME);
        if self.others.len() != before {
            self.publish_presence();
        }
    }

    fn ask_worker<T>(&self, request: impl FnOnce(Sender<T>) -> WorkerEvent) -> Option<T> {
        let (reply, answer) = mpsc::channel();
        self.context.worker.send(request(reply)).ok()?;
        answer.recv_timeout(REPLY_TIMEOUT).ok()
    }

    fn flush_acks(&self, connection: &mut Connection) {
        if connection.acks.is_empty() {
            return;
        }
        let _ = self.context.store.acknowledge_all(&connection.acks);
        connection.acks.clear();
    }

    fn queue_pending(&self, connection: &mut Connection) {
        for entry in self.context.store.pending().unwrap_or_default() {
            connection.enqueue(entry);
        }
    }

    fn caught_up(&self, connection: &mut Connection) {
        let seq = connection
            .phase
            .is_fetching_states()
            .then(|| connection.max_state_seq.max(connection.max_live));
        connection.phase = Phase::CaughtUp;
        self.context.status.update(|state| state.connected(true));
        let _ = self.context.worker.send(WorkerEvent::CaughtUp {
            seq,
            restored: connection.restored,
        });
    }

    fn serve(&mut self, socket: &mut Socket, connection: &mut Connection) -> Outcome {
        let hello = Message::Hello {
            last_seq: connection.last_seq,
            client_id: self.context.client_id.clone(),
            protocol: PROTOCOL_VERSION,
        };
        if !send(socket, &hello) {
            return Outcome::Disconnected;
        }
        loop {
            match socket.read() {
                Ok(tungstenite::Message::Binary(bytes)) => {
                    let Ok(message) = decode(&bytes) else {
                        return Outcome::Disconnected;
                    };
                    if let Some(outcome) = self.handle(socket, connection, message) {
                        return outcome;
                    }
                }
                Ok(tungstenite::Message::Close(frame)) => {
                    connection.close_code = frame.map(|frame| u16::from(frame.code));
                    return Outcome::Disconnected;
                }
                Ok(_) => {}
                Err(tungstenite::Error::Io(error)) if is_timeout(&error) => {
                    self.flush_acks(connection);
                }
                Err(_) => return Outcome::Disconnected,
            }
            if connection.acks.len() >= ACKS_PER_WRITE {
                self.flush_acks(connection);
            }
            if let Some(outcome) = self.take_commands(socket, connection) {
                return outcome;
            }
            if !connection.phase.is_welcomed() {
                if Instant::now() > connection.welcome_deadline {
                    return Outcome::Disconnected;
                }
                continue;
            }
            if matches!(connection.phase, Phase::Streaming { .. })
                && connection.last_backlog.elapsed() >= BACKLOG_QUIET
            {
                self.caught_up(connection);
            }
            if connection
                .retry_at
                .is_some_and(|retry_at| Instant::now() >= retry_at)
            {
                connection.retry_at = None;
                for entry in std::mem::take(&mut connection.deferred) {
                    connection.enqueue(entry);
                }
                self.queue_pending(connection);
            }
            if !self.send_outbox(socket, connection) {
                return Outcome::Disconnected;
            }
            if connection.last_heartbeat.elapsed() >= HEARTBEAT_INTERVAL {
                connection.last_heartbeat = Instant::now();
                if !self.send_awareness(socket) {
                    return Outcome::Disconnected;
                }
                self.prune_presence();
            }
        }
    }

    fn take_commands(
        &mut self,
        socket: &mut Socket,
        connection: &mut Connection,
    ) -> Option<Outcome> {
        loop {
            match self.context.commands.try_recv() {
                Ok(ClientCommand::Push {
                    request_id,
                    doc_id,
                    update,
                }) => {
                    if connection.phase.is_welcomed() {
                        connection.enqueue((request_id, doc_id, update));
                    }
                }
                Ok(ClientCommand::Viewing(object_id)) => {
                    self.view(object_id);
                    self.publish_presence();
                    if connection.phase.is_welcomed() && !self.send_awareness(socket) {
                        return Some(Outcome::Disconnected);
                    }
                }
                Ok(ClientCommand::Editing(editing)) => {
                    self.context.me.editing = editing;
                    self.publish_presence();
                    if connection.phase.is_welcomed() && !self.send_awareness(socket) {
                        return Some(Outcome::Disconnected);
                    }
                }
                Ok(ClientCommand::Stop) | Err(TryRecvError::Disconnected) => {
                    if connection.phase.is_welcomed() {
                        send(
                            socket,
                            &Message::Awareness {
                                client_id: self.context.client_id.clone(),
                                payload: Vec::new(),
                            },
                        );
                    }
                    return Some(Outcome::Stopped);
                }
                Err(TryRecvError::Empty) => return None,
            }
        }
    }

    fn send_outbox(&mut self, socket: &mut Socket, connection: &mut Connection) -> bool {
        connection.refill();
        while connection.allowance >= 1.0 {
            if let Some(suspect) = self.suspect {
                if connection.is_in_flight(suspect) {
                    break;
                }
                match connection
                    .outbox
                    .iter()
                    .position(|entry| entry.0 == suspect)
                {
                    Some(position) => {
                        if let Some(entry) = connection.outbox.remove(position) {
                            connection.outbox.push_front(entry);
                        }
                    }
                    None => self.suspect = None,
                }
            }
            let Some(entry) = connection.outbox.pop_front() else {
                break;
            };
            connection.queued.remove(&entry.0);
            let push = Message::Push {
                request_id: entry.0,
                doc_id: canonical_doc_id(&entry.1),
                update: entry.2.clone(),
            };
            if let Some(reason) = refusal(&push) {
                self.quarantine(Some(connection), entry, reason);
                continue;
            }
            connection.allowance -= 1.0;
            let alone = self.suspect == Some(entry.0);
            connection.in_flight.push_back(Sent::Push(entry));
            if !send(socket, &push) {
                return false;
            }
            if alone {
                break;
            }
        }
        true
    }

    fn forward(&self, connection: &Connection, update: RemoteUpdate) -> bool {
        let event = if update.seq == REPAIRED_SEQ {
            WorkerEvent::State {
                doc_id: update.doc_id,
                update: update.update,
            }
        } else if self.own.is_own(update.seq) {
            WorkerEvent::Skip(update.seq)
        } else {
            WorkerEvent::Remote {
                update,
                advance: !connection.phase.is_fetching_states(),
            }
        };
        self.context.worker.send(event).is_ok()
    }

    fn handle(
        &mut self,
        socket: &mut Socket,
        connection: &mut Connection,
        message: Message,
    ) -> Option<Outcome> {
        match message {
            Message::Welcome {
                head_seq,
                compacted_before,
            } => {
                if connection.phase.is_welcomed() {
                    return None;
                }
                connection.welcomed_at = Some(Instant::now());
                connection.last_backlog = Instant::now();
                self.refreshed = false;
                self.context.status.update(|state| state.connected(false));
                let full_fetch = self.context.store.needs_full_fetch().unwrap_or(false);
                connection.restored = head_seq < connection.last_seq;
                if connection.last_seq < compacted_before || full_fetch || connection.restored {
                    let state_vector = self
                        .ask_worker(|reply| WorkerEvent::StateVector(SPACE_DOC.to_owned(), reply));
                    let Some(state_vector) = state_vector else {
                        return Some(Outcome::Disconnected);
                    };
                    connection.phase = Phase::AwaitingSpaceState;
                    if !request_state(socket, connection, SPACE_DOC.to_owned(), state_vector) {
                        return Some(Outcome::Disconnected);
                    }
                } else if head_seq <= connection.last_seq {
                    connection.phase = Phase::Streaming { head_seq };
                    self.caught_up(connection);
                } else {
                    connection.phase = Phase::Streaming { head_seq };
                }
                self.queue_pending(connection);
                if !self.send_awareness(socket) {
                    return Some(Outcome::Disconnected);
                }
                let _ = self.context.worker.send(WorkerEvent::Connected);
                None
            }
            Message::Updates(updates) => {
                connection.last_backlog = Instant::now();
                for update in updates {
                    connection.max_seen = connection.max_seen.max(update.seq);
                    connection.max_live = connection.max_live.max(update.seq);
                    if !self.forward(connection, update) {
                        return Some(Outcome::Stopped);
                    }
                }
                self.own.passed(connection.max_seen);
                if let Phase::Streaming { head_seq } = connection.phase
                    && connection.max_seen >= head_seq
                {
                    self.caught_up(connection);
                }
                None
            }
            Message::Ack { request_id, seq } => {
                connection.take_in_flight(
                    |sent| matches!(sent, Sent::Push(entry) if entry.0 == request_id),
                );
                self.strikes.remove(&request_id);
                if self.suspect == Some(request_id) {
                    self.suspect = None;
                }
                self.own.acknowledged(seq);
                connection.acks.push(request_id);
                connection.retry_delay = FIRST_RETRY_DELAY;
                self.context
                    .status
                    .update(|state| state.acknowledged(request_id));
                None
            }
            Message::State {
                doc_id,
                seq,
                update,
            } => {
                connection.take_in_flight(|sent| matches!(sent, Sent::State));
                connection.max_state_seq = connection.max_state_seq.max(seq);
                let is_space = doc_id == SPACE_DOC;
                let event = WorkerEvent::State {
                    doc_id: doc_id.clone(),
                    update,
                };
                if self.context.worker.send(event).is_err() {
                    return Some(Outcome::Stopped);
                }
                match &mut connection.phase {
                    Phase::AwaitingSpaceState if is_space => {
                        let Some(documents) = self.ask_worker(WorkerEvent::DocList) else {
                            return Some(Outcome::Disconnected);
                        };
                        let mut expected = HashSet::new();
                        for (doc_id, state_vector) in documents {
                            if doc_id == SPACE_DOC {
                                continue;
                            }
                            expected.insert(doc_id.clone());
                            if !request_state(socket, connection, doc_id, state_vector) {
                                return Some(Outcome::Disconnected);
                            }
                        }
                        if expected.is_empty() {
                            self.caught_up(connection);
                        } else {
                            connection.phase = Phase::AwaitingDocStates(expected);
                        }
                    }
                    Phase::AwaitingDocStates(expected) => {
                        expected.remove(&doc_id);
                        if expected.is_empty() {
                            self.caught_up(connection);
                        }
                    }
                    _ => {}
                }
                None
            }
            Message::Awareness { client_id, payload } => {
                self.receive_awareness(client_id, &payload);
                None
            }
            Message::Error { code, message } => match code {
                ERROR_UNAUTHORIZED => Some(Outcome::Unauthorized),
                ERROR_NOT_MEMBER => Some(Outcome::Fatal(NOT_SHARED)),
                ERROR_NOT_FOUND => Some(Outcome::Fatal(NOT_FOUND)),
                ERROR_SERVER if message == RATE_LIMITED => {
                    if let Some(Sent::Push(entry)) =
                        connection.take_in_flight(|sent| matches!(sent, Sent::Push(_)))
                    {
                        connection.deferred.push(entry);
                    }
                    let delay = jittered(connection.retry_delay);
                    connection.retry_delay = (connection.retry_delay * 2).min(LONGEST_BACKOFF);
                    connection.retry_at = Some(Instant::now() + delay);
                    None
                }
                ERROR_PROTOCOL if !connection.phase.is_welcomed() => {
                    Some(Outcome::Fatal(UPDATE_PLEC))
                }
                ERROR_TOO_LARGE | ERROR_PROTOCOL => match connection.in_flight.pop_front() {
                    Some(Sent::Push(entry)) => {
                        let reason = if code == ERROR_TOO_LARGE {
                            TOO_LARGE
                        } else {
                            connection.rejected = true;
                            INVALID
                        };
                        self.strike(Some(connection), entry, reason);
                        None
                    }
                    Some(Sent::State) | None if code == ERROR_TOO_LARGE => None,
                    Some(Sent::State) | None => Some(Outcome::Disconnected),
                },
                _ => Some(Outcome::Disconnected),
            },
            Message::Hello { .. } | Message::Push { .. } | Message::StateRequest { .. } => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::OwnPushes;

    #[test]
    fn own_pushes_at_or_below_the_cursor_are_forgotten() {
        let mut own = OwnPushes::default();
        for seq in 1..=10_000u64 {
            own.acknowledged(seq * 2);
            own.passed(seq * 2 - 1);
            assert!(own.len() <= 1, "{} kept at seq {seq}", own.len());
        }
        own.acknowledged(30_000);
        own.acknowledged(30_002);
        assert!(own.is_own(30_000));
        own.passed(30_000);
        assert!(!own.is_own(30_000));
        assert!(own.is_own(30_002));
        assert_eq!(own.len(), 1);
    }
}
