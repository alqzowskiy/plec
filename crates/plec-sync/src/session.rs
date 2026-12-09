use std::collections::{BTreeSet, HashMap};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use plec_core::{SyncActor, VaultChange, VaultObserver, Workspace};

use crate::SyncError;
use crate::bridge::{Bridge, LocalUpdate};
use crate::client::{self, ClientCommand, ClientContext};
use crate::protocol::RemoteUpdate;
use crate::store::SyncStore;

const SAVE_INTERVAL: Duration = Duration::from_millis(500);
const UNKNOWN_MEMBER: &str = "Team member";
const TEAM_NAME: &str = "Team";
const TEAM_SESSION: &str = "sync:team";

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
}

pub trait SessionObserver: Send + Sync {
    fn status_changed(&self, status: SyncStatus);
    fn presence_changed(&self, members: Vec<Presence>);
    fn remote_objects_changed(&self, object_ids: Vec<String>);
}

pub trait TokenProvider: Send + Sync {
    fn access_token(&self) -> Result<String, SyncError>;
    fn refresh(&self) -> Result<String, SyncError>;
}

pub struct SessionConfig {
    pub server: String,
    pub space_id: String,
    pub client_id: String,
    pub user: Presence,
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
        }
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
        if let Some(status) = changed {
            self.observer.status_changed(status);
        }
    }

    fn current(&self) -> SyncStatus {
        lock(&self.state).status()
    }
}

pub(crate) enum WorkerEvent {
    Local(Vec<VaultChange>),
    Remote { update: RemoteUpdate, advance: bool },
    Skip(u64),
    State { doc_id: String, update: Vec<u8> },
    CaughtUp(Option<u64>),
    StateVector(String, Sender<Vec<u8>>),
    DocList(Sender<Vec<(String, Vec<u8>)>>),
    Connected,
    Stop,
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
}

impl Worker {
    fn run(mut self) {
        let mut next_save = Instant::now() + SAVE_INTERVAL;
        loop {
            let timeout = next_save.saturating_duration_since(Instant::now());
            match self.events.recv_timeout(timeout) {
                Ok(WorkerEvent::Stop) | Err(RecvTimeoutError::Disconnected) => {
                    self.save();
                    return;
                }
                Ok(event) => self.handle(event),
                Err(RecvTimeoutError::Timeout) => {}
            }
            if Instant::now() >= next_save {
                self.save();
                next_save = Instant::now() + SAVE_INTERVAL;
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
            }
            WorkerEvent::Remote { update, advance } => {
                let actor = self.actor_for(&update.author_user_id);
                if let Ok(updates) =
                    self.bridge
                        .apply_remote(&update.doc_id, &update.update, &actor)
                {
                    self.push(updates);
                }
                self.report_changes();
                if advance {
                    self.applied_seq = self.applied_seq.max(update.seq);
                }
            }
            WorkerEvent::Skip(seq) => {
                self.applied_seq = self.applied_seq.max(seq);
            }
            WorkerEvent::State { doc_id, update } => {
                if let Ok(updates) = self
                    .bridge
                    .apply_remote(&doc_id, &update, &Self::team_actor())
                {
                    self.push(updates);
                }
                self.report_changes();
            }
            WorkerEvent::CaughtUp(seq) => {
                if let Some(seq) = seq {
                    self.applied_seq = seq;
                }
                if !self.ingested {
                    self.ingested = true;
                    if let Ok(updates) = self.bridge.seed_from_files() {
                        self.push(updates);
                    }
                }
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
            WorkerEvent::Connected | WorkerEvent::Stop => {}
        }
        self.bridge.take_problems();
    }

    fn report_changes(&mut self) {
        let changed = self.bridge.take_changed_objects();
        if !changed.is_empty() {
            self.observer.remote_objects_changed(changed);
        }
    }

    fn push(&mut self, updates: Vec<LocalUpdate>) {
        for LocalUpdate { doc_id, update } in updates {
            let request_id = self.next_request_id;
            self.next_request_id += 1;
            let _ = self.store.append_pending(request_id, &doc_id, &update);
            self.status.update(|state| state.queued(request_id));
            let _ = self.client.send(ClientCommand::Push {
                request_id,
                doc_id,
                update,
            });
        }
    }

    fn save(&mut self) {
        for (doc_id, state) in self.bridge.dirty_docs() {
            let _ = self.store.save_doc(&doc_id, &state);
        }
        if self.applied_seq != self.saved_seq && self.store.set_last_seq(self.applied_seq).is_ok() {
            self.saved_seq = self.applied_seq;
        }
    }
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
        let pending = store.pending()?;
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
        };
        let worker = thread::Builder::new()
            .name("plec-sync-worker".to_owned())
            .spawn(move || worker.run())?;
        let mut me = config.user;
        me.client_id = config.client_id.clone();
        let context = ClientContext {
            url,
            client_id: config.client_id,
            me,
            tokens,
            observer,
            store,
            worker: events.clone(),
            commands: command_receiver,
            status: status.clone(),
            names,
        };
        let client = thread::Builder::new()
            .name("plec-sync-client".to_owned())
            .spawn(move || client::run(context))?;
        Ok(Self {
            workspace,
            forwarder,
            forwarding,
            events,
            commands,
            status,
            worker: Some(worker),
            client: Some(client),
        })
    }

    pub fn set_viewing(&self, object_id: Option<String>) {
        let _ = self.commands.send(ClientCommand::Viewing(object_id));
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
            let _ = client.join();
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
