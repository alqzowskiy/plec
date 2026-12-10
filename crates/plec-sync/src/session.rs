use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use plec_core::{SyncActor, VaultChange, VaultObserver, Workspace};

use crate::SyncError;
use crate::api::Api;
use crate::bridge::{Bridge, LocalUpdate};
use crate::client::{self, ClientCommand, ClientContext};
use crate::doc::AttachmentEntry;
use crate::protocol::RemoteUpdate;
use crate::split::{LARGEST_PUSH_BYTES, split_update};
use crate::store::{PendingEntry, SyncStore};

const SAVE_INTERVAL: Duration = Duration::from_millis(500);
const ATTACHMENT_SCAN_INTERVAL: Duration = Duration::from_secs(3);
const TRANSFER_RETRY_DELAY: Duration = Duration::from_secs(30);
const UNKNOWN_MEMBER: &str = "Team member";
const TEAM_NAME: &str = "Team";
const TEAM_SESSION: &str = "sync:team";
const LARGEST_REMOTE_BATCH: usize = 256;
const CLIENT_STOP_WAIT: Duration = Duration::from_secs(1);

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncStatus {
    Offline,
    Connecting,
    Syncing { pending: u64 },
    Synced,
    Error(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Presence {
    pub client_id: String,
    pub user_id: String,
    pub name: String,
    pub color: String,
    pub object_id: Option<String>,
    pub editing: bool,
}

pub trait SessionObserver: Send + Sync {
    fn status_changed(&self, status: SyncStatus);
    fn presence_changed(&self, members: Vec<Presence>);
    fn remote_objects_changed(&self, object_ids: Vec<String>);
    fn problems_reported(&self, _problems: Vec<String>) {}
}

pub trait TokenProvider: Send + Sync {
    fn access_token(&self) -> Result<String, SyncError>;
    fn refresh(&self) -> Result<String, SyncError>;
}

pub(crate) struct SharedTokens {
    provider: Arc<dyn TokenProvider>,
    generation: AtomicU64,
    flight: Mutex<()>,
}

impl SharedTokens {
    fn new(provider: Arc<dyn TokenProvider>) -> Self {
        Self {
            provider,
            generation: AtomicU64::new(0),
            flight: Mutex::new(()),
        }
    }

    pub fn access(&self) -> Result<(String, u64), SyncError> {
        let generation = self.generation.load(Ordering::SeqCst);
        Ok((self.provider.access_token()?, generation))
    }

    pub fn refresh(&self, seen: u64) -> Result<String, SyncError> {
        let _flight = lock(&self.flight);
        if self.generation.load(Ordering::SeqCst) != seen {
            return self.provider.access_token();
        }
        let token = self.provider.refresh()?;
        self.generation.fetch_add(1, Ordering::SeqCst);
        Ok(token)
    }
}

pub struct SessionConfig {
    pub server: String,
    pub space_id: String,
    pub client_id: String,
    pub user: Presence,
    pub api: Api,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Connection {
    Offline,
    Connecting,
    Connected { caught_up: bool },
}

pub(crate) struct StatusState {
    connection: Connection,
    pending: BTreeSet<u64>,
    error: Option<String>,
    published: Option<SyncStatus>,
}

impl StatusState {
    pub fn connecting(&mut self) {
        self.connection = Connection::Connecting;
    }

    pub fn offline(&mut self) {
        self.connection = Connection::Offline;
    }

    pub fn connected(&mut self, caught_up: bool) {
        self.connection = Connection::Connected { caught_up };
    }

    pub fn fail(&mut self, message: String) {
        self.connection = Connection::Offline;
        self.error = Some(message);
    }

    pub fn acknowledged(&mut self, request_id: u64) {
        self.pending.remove(&request_id);
    }

    fn queued(&mut self, request_id: u64) {
        self.pending.insert(request_id);
    }

    fn status(&self) -> SyncStatus {
        if let Some(message) = &self.error {
            return SyncStatus::Error(message.clone());
        }
        let pending = self.pending.len() as u64;
        match self.connection {
            Connection::Offline => SyncStatus::Offline,
            Connection::Connecting => SyncStatus::Connecting,
            Connection::Connected { caught_up: true } if pending == 0 => SyncStatus::Synced,
            Connection::Connected { .. } => SyncStatus::Syncing { pending },
        }
    }
}

pub(crate) struct StatusCell {
    state: Mutex<StatusState>,
    notifying: Mutex<()>,
    observer: Arc<dyn SessionObserver>,
    silent: AtomicBool,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl StatusCell {
    fn new(observer: Arc<dyn SessionObserver>, pending: BTreeSet<u64>) -> Self {
        Self {
            state: Mutex::new(StatusState {
                connection: Connection::Connecting,
                pending,
                error: None,
                published: None,
            }),
            notifying: Mutex::new(()),
            observer,
            silent: AtomicBool::new(false),
        }
    }

    fn silence(&self) {
        let _notifying = lock(&self.notifying);
        self.silent.store(true, Ordering::SeqCst);
    }

    pub fn update(&self, change: impl FnOnce(&mut StatusState)) {
        let _notifying = lock(&self.notifying);
        let changed = {
            let mut state = lock(&self.state);
            change(&mut state);
            let status = state.status();
            (state.published.as_ref() != Some(&status)).then(|| {
                state.published = Some(status.clone());
                status
            })
        };
        if let Some(status) = changed
            && !self.silent.load(Ordering::SeqCst)
        {
            self.observer.status_changed(status);
        }
    }

    fn current(&self) -> SyncStatus {
        lock(&self.state).status()
    }
}

pub(crate) enum WorkerEvent {
    Local(Vec<VaultChange>),
    Remote {
        update: RemoteUpdate,
        advance: bool,
    },
    Skip(u64),
    State {
        doc_id: String,
        update: Vec<u8>,
    },
    CaughtUp {
        seq: Option<u64>,
        restored: bool,
    },
    StateVector(String, Sender<Vec<u8>>),
    DocList(Sender<Vec<(String, Vec<u8>)>>),
    Connected,
    Uploaded {
        relative: String,
        entry: AttachmentEntry,
    },
    Downloaded {
        relative: String,
        entry: AttachmentEntry,
    },
    TransferFailed {
        relative: String,
    },
    Stop,
}

enum Transfer {
    Upload {
        relative: String,
        absolute: PathBuf,
    },
    Download {
        relative: String,
        entry: AttachmentEntry,
    },
}

struct Transfers {
    api: Api,
    space_id: String,
    root: PathBuf,
    tokens: Arc<SharedTokens>,
    jobs: Receiver<Transfer>,
    events: Sender<WorkerEvent>,
}

impl Transfers {
    fn authorized<T>(&self, call: impl Fn(&str) -> Result<T, SyncError>) -> Result<T, SyncError> {
        let (token, generation) = self.tokens.access()?;
        match call(&token) {
            Err(SyncError::Unauthorized) => call(&self.tokens.refresh(generation)?),
            other => other,
        }
    }

    fn run(self) {
        while let Ok(job) = self.jobs.recv() {
            let event = match job {
                Transfer::Upload { relative, absolute } => match self.authorized(|token| {
                    self.api.upload_attachment(token, &self.space_id, &absolute)
                }) {
                    Ok(entry) => WorkerEvent::Uploaded { relative, entry },
                    Err(_) => WorkerEvent::TransferFailed { relative },
                },
                Transfer::Download { relative, entry } => {
                    let destination = relative
                        .split('/')
                        .fold(self.root.clone(), |path, segment| path.join(segment));
                    match self.authorized(|token| {
                        self.api.download_attachment(
                            token,
                            &self.space_id,
                            &entry.sha256,
                            &destination,
                        )
                    }) {
                        Ok(()) => WorkerEvent::Downloaded { relative, entry },
                        Err(_) => WorkerEvent::TransferFailed { relative },
                    }
                }
            };
            if self.events.send(event).is_err() {
                return;
            }
        }
    }
}

struct Forwarder {
    sender: Mutex<Option<Sender<WorkerEvent>>>,
}

impl VaultObserver for Forwarder {
    fn vault_changed(&self, changes: &[VaultChange]) {
        if let Some(sender) = lock(&self.sender).as_ref() {
            let _ = sender.send(WorkerEvent::Local(changes.to_vec()));
        }
    }
}

struct Worker {
    bridge: Bridge,
    store: SyncStore,
    events: Receiver<WorkerEvent>,
    client: Sender<ClientCommand>,
    status: Arc<StatusCell>,
    observer: Arc<dyn SessionObserver>,
    names: Arc<Mutex<HashMap<String, String>>>,
    next_request_id: u64,
    applied_seq: u64,
    saved_seq: u64,
    ingested: bool,
    transfers: Sender<Transfer>,
    in_flight: HashSet<String>,
    failed: HashMap<String, Instant>,
}

impl Worker {
    fn run(mut self) {
        let recovered = self.bridge.recover(&Self::team_actor());
        self.push(recovered);
        self.report_changes();
        self.report_problems();
        let mut next_save = Instant::now() + SAVE_INTERVAL;
        let mut next_scan = Instant::now() + ATTACHMENT_SCAN_INTERVAL;
        let mut waiting: Option<WorkerEvent> = None;
        loop {
            let event = match waiting.take() {
                Some(event) => Ok(event),
                None => {
                    let timeout = next_save
                        .min(next_scan)
                        .saturating_duration_since(Instant::now());
                    self.events.recv_timeout(timeout)
                }
            };
            match event {
                Ok(WorkerEvent::Stop) | Err(RecvTimeoutError::Disconnected) => {
                    self.save();
                    return;
                }
                Ok(event) if is_remote(&event) => {
                    let mut batch = vec![event];
                    while batch.len() < LARGEST_REMOTE_BATCH {
                        match self.events.try_recv() {
                            Ok(next) if is_remote(&next) => batch.push(next),
                            Ok(next) => {
                                waiting = Some(next);
                                break;
                            }
                            Err(_) => break,
                        }
                    }
                    self.receive(batch);
                }
                Ok(event) => self.handle(event),
                Err(RecvTimeoutError::Timeout) => {}
            }
            if Instant::now() >= next_save {
                self.save();
                next_save = Instant::now() + SAVE_INTERVAL;
            }
            if Instant::now() >= next_scan {
                self.check_attachments(true);
                next_scan = Instant::now() + ATTACHMENT_SCAN_INTERVAL;
            }
        }
    }

    fn check_attachments(&mut self, uploads: bool) {
        if !self.ingested {
            return;
        }
        let mut jobs: Vec<Transfer> = Vec::new();
        if uploads {
            for (relative, absolute) in self.bridge.local_attachment_changes().unwrap_or_default() {
                jobs.push(Transfer::Upload { relative, absolute });
            }
        }
        for (relative, entry) in self.bridge.attachment_needs() {
            jobs.push(Transfer::Download { relative, entry });
        }
        for job in jobs {
            let relative = match &job {
                Transfer::Upload { relative, .. } | Transfer::Download { relative, .. } => {
                    relative.clone()
                }
            };
            let waiting = self
                .failed
                .get(&relative)
                .is_some_and(|retry_at| Instant::now() < *retry_at);
            if self.in_flight.contains(&relative) || waiting {
                continue;
            }
            if self.transfers.send(job).is_ok() {
                self.in_flight.insert(relative);
            }
        }
    }

    fn team_actor() -> SyncActor {
        SyncActor {
            name: TEAM_NAME.to_owned(),
            session: TEAM_SESSION.to_owned(),
        }
    }

    fn actor_for(&self, user_id: &str) -> SyncActor {
        if user_id.is_empty() {
            return Self::team_actor();
        }
        let name = lock(&self.names)
            .get(user_id)
            .cloned()
            .unwrap_or_else(|| UNKNOWN_MEMBER.to_owned());
        SyncActor {
            name,
            session: format!("sync:{user_id}"),
        }
    }

    fn handle(&mut self, event: WorkerEvent) {
        match event {
            WorkerEvent::Local(changes) => {
                for change in &changes {
                    if let Ok(updates) = self.bridge.on_local_change(change) {
                        self.push(updates);
                    }
                }
                self.bridge.take_changed_objects();
                self.check_attachments(true);
            }
            event @ (WorkerEvent::Remote { .. }
            | WorkerEvent::Skip(_)
            | WorkerEvent::State { .. }) => self.receive(vec![event]),
            WorkerEvent::CaughtUp { seq, restored } => {
                if let Some(seq) = seq {
                    self.applied_seq = seq;
                    if self.save() && self.store.needs_full_fetch().unwrap_or(false) {
                        let _ = self.store.set_full_fetch(false);
                    }
                }
                if restored {
                    let updates = self.bridge.full_updates();
                    self.push(updates);
                }
                if !self.ingested {
                    self.ingested = true;
                    if let Ok(updates) = self.bridge.seed_from_files() {
                        self.push(updates);
                    }
                }
                self.check_attachments(true);
            }
            WorkerEvent::StateVector(doc_id, reply) => {
                let _ = reply.send(self.bridge.state_vector(&doc_id));
            }
            WorkerEvent::DocList(reply) => {
                let documents = self
                    .bridge
                    .known_doc_ids()
                    .into_iter()
                    .map(|doc_id| {
                        let state_vector = self.bridge.state_vector(&doc_id);
                        (doc_id, state_vector)
                    })
                    .collect();
                let _ = reply.send(documents);
            }
            WorkerEvent::Connected => {
                self.failed.clear();
                self.check_attachments(true);
            }
            WorkerEvent::Uploaded { relative, entry } => {
                self.in_flight.remove(&relative);
                if let Ok(updates) = self.bridge.attachment_uploaded(&relative, &entry) {
                    self.push(updates);
                }
            }
            WorkerEvent::Downloaded { relative, entry } => {
                self.in_flight.remove(&relative);
                let _ = self.bridge.attachment_downloaded(&relative, &entry);
            }
            WorkerEvent::TransferFailed { relative } => {
                self.in_flight.remove(&relative);
                self.failed
                    .insert(relative, Instant::now() + TRANSFER_RETRY_DELAY);
            }
            WorkerEvent::Stop => {}
        }
        self.report_problems();
    }

    fn receive(&mut self, batch: Vec<WorkerEvent>) {
        let mut space_changed = false;
        for event in batch {
            match event {
                WorkerEvent::Remote { update, advance } => {
                    let actor = self.actor_for(&update.author_user_id);
                    let _ = self
                        .bridge
                        .receive_remote(&update.doc_id, &update.update, &actor);
                    if advance {
                        self.applied_seq = self.applied_seq.max(update.seq);
                    }
                    space_changed |= update.doc_id == crate::doc::SPACE_DOC;
                }
                WorkerEvent::Skip(seq) => {
                    self.applied_seq = self.applied_seq.max(seq);
                }
                WorkerEvent::State { doc_id, update } => {
                    let _ = self
                        .bridge
                        .receive_remote(&doc_id, &update, &Self::team_actor());
                    space_changed |= doc_id == crate::doc::SPACE_DOC;
                }
                _ => {}
            }
        }
        self.save();
        if space_changed {
            self.check_attachments(false);
        }
        self.report_problems();
    }

    fn report_problems(&mut self) {
        let problems = self.bridge.take_problems();
        if !problems.is_empty() {
            self.observer.problems_reported(problems);
        }
    }

    fn report_changes(&mut self) {
        let changed = self.bridge.take_changed_objects();
        if !changed.is_empty() {
            self.observer.remote_objects_changed(changed);
        }
    }

    fn push(&mut self, updates: Vec<LocalUpdate>) {
        for LocalUpdate { doc_id, update } in updates {
            let pieces = split_update(&update, LARGEST_PUSH_BYTES).unwrap_or_else(|_| vec![update]);
            for update in pieces {
                let request_id = self.next_request_id;
                self.next_request_id += 1;
                let _ = self.store.append_pending(request_id, &doc_id, &update);
                self.status.update(|state| state.queued(request_id));
                let _ = self.client.send(ClientCommand::Push {
                    request_id,
                    doc_id: doc_id.clone(),
                    update,
                });
            }
        }
    }

    fn save(&mut self) -> bool {
        let persisted = if self.bridge.has_plans() {
            self.bridge.persist()
        } else {
            self.bridge.save_dirty()
        };
        if persisted.is_err() {
            return false;
        }
        let mut saved = true;
        if self.applied_seq != self.saved_seq {
            saved = self.store.set_last_seq(self.applied_seq).is_ok();
            if saved {
                self.saved_seq = self.applied_seq;
            }
        }
        let mut updates = self.bridge.render_received();
        updates.extend(self.bridge.retry_renders());
        self.push(updates);
        self.report_changes();
        let _ = self.bridge.flush_unwritten();
        saved
    }
}

fn is_remote(event: &WorkerEvent) -> bool {
    matches!(
        event,
        WorkerEvent::Remote { .. } | WorkerEvent::Skip(_) | WorkerEvent::State { .. }
    )
}

fn split_pending(
    store: &SyncStore,
    pending: Vec<PendingEntry>,
) -> Result<Vec<PendingEntry>, SyncError> {
    let mut next_request_id = pending.iter().map(|(id, _, _)| id + 1).max().unwrap_or(1);
    let mut kept = Vec::new();
    for (request_id, doc_id, update) in pending {
        let pieces = match split_update(&update, LARGEST_PUSH_BYTES) {
            Ok(pieces) if pieces.len() > 1 => pieces,
            _ => {
                kept.push((request_id, doc_id, update));
                continue;
            }
        };
        for piece in pieces {
            store.append_pending(next_request_id, &doc_id, &piece)?;
            kept.push((next_request_id, doc_id.clone(), piece));
            next_request_id += 1;
        }
        store.acknowledge(request_id)?;
    }
    Ok(kept)
}

pub struct Session {
    workspace: Arc<Workspace>,
    forwarder: Arc<dyn VaultObserver>,
    forwarding: Arc<Forwarder>,
    events: Sender<WorkerEvent>,
    commands: Sender<ClientCommand>,
    status: Arc<StatusCell>,
    worker: Option<JoinHandle<()>>,
    client: Option<JoinHandle<()>>,
    client_done: Receiver<()>,
    client_store: SyncStore,
    client_alive: Arc<AtomicBool>,
}

impl Session {
    pub fn start(
        workspace: Arc<Workspace>,
        config: SessionConfig,
        tokens: Arc<dyn TokenProvider>,
        observer: Arc<dyn SessionObserver>,
    ) -> Result<Self, SyncError> {
        let url = client::sync_url(&config.server, &config.space_id)?;
        let store = SyncStore::open(workspace.root())?;
        let mut bridge = Bridge::new(workspace.clone(), store.clone())?;
        if bridge.lost_documents() {
            store.set_full_fetch(true)?;
        }
        let pending = split_pending(&store, store.pending()?)?;
        for (_, doc_id, update) in &pending {
            let _ = bridge.apply_local(doc_id, update);
        }
        let pending_ids: BTreeSet<u64> = pending.iter().map(|(id, _, _)| *id).collect();
        let next_request_id = pending_ids.last().map_or(1, |last| last + 1);
        let applied_seq = store.last_seq()?;
        let status = Arc::new(StatusCell::new(observer.clone(), pending_ids));
        status.update(|state| state.connecting());
        let (events, event_receiver) = mpsc::channel();
        let (commands, command_receiver) = mpsc::channel();
        let names = Arc::new(Mutex::new(HashMap::from([(
            config.user.user_id.clone(),
            config.user.name.clone(),
        )])));
        let forwarding = Arc::new(Forwarder {
            sender: Mutex::new(Some(events.clone())),
        });
        let forwarder: Arc<dyn VaultObserver> = forwarding.clone();
        workspace.subscribe(forwarder.clone());
        let tokens = Arc::new(SharedTokens::new(tokens));
        let (transfers, transfer_jobs) = mpsc::channel();
        let transfer_thread = Transfers {
            api: config.api.clone(),
            space_id: config.space_id.clone(),
            root: workspace.root().to_path_buf(),
            tokens: tokens.clone(),
            jobs: transfer_jobs,
            events: events.clone(),
        };
        thread::Builder::new()
            .name("plec-sync-transfers".to_owned())
            .spawn(move || transfer_thread.run())?;
        let worker = Worker {
            bridge,
            store: store.clone(),
            events: event_receiver,
            client: commands.clone(),
            status: status.clone(),
            observer: observer.clone(),
            names: names.clone(),
            next_request_id,
            applied_seq,
            saved_seq: applied_seq,
            ingested: false,
            transfers,
            in_flight: HashSet::new(),
            failed: HashMap::new(),
        };
        let worker = thread::Builder::new()
            .name("plec-sync-worker".to_owned())
            .spawn(move || worker.run())?;
        let mut me = config.user;
        me.client_id = config.client_id.clone();
        let client_store = store.revocable();
        let client_alive = Arc::new(AtomicBool::new(true));
        let context = ClientContext {
            url,
            client_id: config.client_id,
            me,
            tokens,
            observer,
            store: client_store.clone(),
            worker: events.clone(),
            commands: command_receiver,
            status: status.clone(),
            names,
            alive: client_alive.clone(),
        };
        let (client_finished, client_done) = mpsc::channel();
        let client = thread::Builder::new()
            .name("plec-sync-client".to_owned())
            .spawn(move || {
                client::run(context);
                let _ = client_finished.send(());
            })?;
        Ok(Self {
            workspace,
            forwarder,
            forwarding,
            events,
            commands,
            status,
            worker: Some(worker),
            client: Some(client),
            client_done,
            client_store,
            client_alive,
        })
    }

    pub fn set_viewing(&self, object_id: Option<String>) {
        let _ = self.commands.send(ClientCommand::Viewing(object_id));
    }

    pub fn set_editing(&self, editing: bool) {
        let _ = self.commands.send(ClientCommand::Editing(editing));
    }

    pub fn status(&self) -> SyncStatus {
        self.status.current()
    }

    pub fn stop(mut self) {
        self.shutdown();
    }

    fn shutdown(&mut self) {
        self.workspace.unsubscribe(&self.forwarder);
        lock(&self.forwarding.sender).take();
        let _ = self.commands.send(ClientCommand::Stop);
        if let Some(client) = self.client.take() {
            match self.client_done.recv_timeout(CLIENT_STOP_WAIT) {
                Ok(()) | Err(RecvTimeoutError::Disconnected) => {
                    let _ = client.join();
                }
                Err(RecvTimeoutError::Timeout) => {
                    self.client_alive.store(false, Ordering::SeqCst);
                    self.client_store.retire();
                    self.status.silence();
                }
            }
        }
        let _ = self.events.send(WorkerEvent::Stop);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.shutdown();
    }
}
