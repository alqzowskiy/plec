use std::collections::HashSet;
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use plec_core as core;
use plec_sync::doc::{SPACE_DOC, new_doc, object_entries};
use plec_sync::split::{LARGEST_PUSH_BYTES, split_update};
use plec_sync::store::existing_link;
use plec_sync::{
    Api, Bridge, Link, Presence, Session, SessionConfig, SessionObserver, SyncError, SyncStatus,
    SyncStore, TokenProvider,
};
use yrs::updates::decoder::Decode;
use yrs::{Transact, Update};

use crate::workspace::Workspace;

pub const DEFAULT_SYNC_SERVER: &str = "https://sync.plec.dev";
const SYNC_SERVER_VARIABLE: &str = "PLEC_SYNC_URL";
const SIGN_IN_AGAIN: &str = "Sign in again";
const WAIT_STEP: Duration = Duration::from_millis(200);
const OFFLINE_LIMIT: Duration = Duration::from_secs(30);
const STALL_LIMIT: Duration = Duration::from_secs(120);
const UNREACHABLE: &str = "Plec could not reach the sync server";
const STALLED: &str = "The sync server stopped answering";
const CANCELLED: &str = "Cancelled";
const IGNORED_ENTRIES: [&str; 1] = [".DS_Store"];

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum SyncFailure {
    #[error("{message}")]
    Unauthorized { message: String },
    #[error("{message}")]
    Network { message: String },
    #[error("{message}")]
    Rejected { message: String },
    #[error("{message}")]
    Storage { message: String },
    #[error("{message}")]
    InvalidArgument { message: String },
    #[error("{message}")]
    Cancelled { message: String },
    #[error("{message}")]
    Refused { status: u16, message: String },
}

fn team_failure(error: SyncError) -> SyncFailure {
    match error {
        SyncError::Http { status, message } => SyncFailure::Refused {
            message: if message.is_empty() {
                format!("The server answered with status {status}")
            } else {
                message
            },
            status,
        },
        other => other.into(),
    }
}

impl From<SyncError> for SyncFailure {
    fn from(error: SyncError) -> Self {
        match error {
            SyncError::Unauthorized => SyncFailure::Unauthorized {
                message: SIGN_IN_AGAIN.to_owned(),
            },
            SyncError::Network(message) => SyncFailure::Network { message },
            SyncError::Http { status, message } => SyncFailure::Rejected {
                message: rejection_message(status, &message),
            },
            other => SyncFailure::Storage {
                message: other.to_string(),
            },
        }
    }
}

impl From<core::PlecError> for SyncFailure {
    fn from(error: core::PlecError) -> Self {
        SyncFailure::Storage {
            message: error.to_string(),
        }
    }
}

impl From<std::io::Error> for SyncFailure {
    fn from(error: std::io::Error) -> Self {
        SyncFailure::Storage {
            message: error.to_string(),
        }
    }
}

impl From<uniffi::UnexpectedUniFFICallbackError> for SyncFailure {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        SyncFailure::Network {
            message: error.reason,
        }
    }
}

impl From<SyncFailure> for SyncError {
    fn from(failure: SyncFailure) -> Self {
        match failure {
            SyncFailure::Unauthorized { .. } => SyncError::Unauthorized,
            other => SyncError::Network(other.to_string()),
        }
    }
}

fn rejection_message(status: u16, message: &str) -> String {
    match status {
        403 => "Your account is not a member of this team".to_owned(),
        404 => "This space was not found on the server".to_owned(),
        _ if message.is_empty() => format!("The server answered with status {status}"),
        _ => format!("The server answered with status {status}: {message}"),
    }
}

fn status_failure(message: String) -> SyncFailure {
    if message == SIGN_IN_AGAIN {
        SyncFailure::Unauthorized { message }
    } else {
        SyncFailure::Rejected { message }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UserRecord {
    pub id: String,
    pub name: String,
    pub email: String,
    pub image_url: Option<String>,
}

impl From<plec_sync::User> for UserRecord {
    fn from(user: plec_sync::User) -> Self {
        Self {
            id: user.id,
            name: user.name,
            email: user.email,
            image_url: user.image_url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TeamRecord {
    pub id: String,
    pub name: String,
    pub role: String,
}

impl From<plec_sync::Team> for TeamRecord {
    fn from(team: plec_sync::Team) -> Self {
        Self {
            id: team.id,
            name: team.name,
            role: team.role,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TokensRecord {
    pub access_token: String,
    pub refresh_token: String,
    pub user: UserRecord,
}

impl From<plec_sync::Tokens> for TokensRecord {
    fn from(tokens: plec_sync::Tokens) -> Self {
        Self {
            access_token: tokens.access_token,
            refresh_token: tokens.refresh_token,
            user: tokens.user.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MeRecord {
    pub user: UserRecord,
    pub teams: Vec<TeamRecord>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SharedSpaceRecord {
    pub id: String,
    pub name: String,
    pub team: TeamRecord,
    pub member_count: u64,
}

impl From<plec_sync::SharedSpace> for SharedSpaceRecord {
    fn from(space: plec_sync::SharedSpace) -> Self {
        Self {
            id: space.id,
            name: space.name,
            team: space.team.into(),
            member_count: space.member_count,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MemberRecord {
    pub user_id: String,
    pub name: String,
    pub email: Option<String>,
    pub image_url: Option<String>,
    pub role: String,
}

impl From<plec_sync::Member> for MemberRecord {
    fn from(member: plec_sync::Member) -> Self {
        Self {
            user_id: member.user_id,
            name: member.name,
            email: member.email,
            image_url: member.image_url,
            role: member.role,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InvitationRecord {
    pub id: String,
    pub team_id: String,
    pub team_name: String,
    pub email: String,
    pub role: String,
    pub inviter_name: Option<String>,
    pub created_at: u64,
}

impl From<plec_sync::Invitation> for InvitationRecord {
    fn from(invitation: plec_sync::Invitation) -> Self {
        Self {
            id: invitation.id,
            team_id: invitation.team.id,
            team_name: invitation.team.name,
            email: invitation.email,
            role: invitation.role,
            inviter_name: invitation.inviter_name,
            created_at: invitation.created_at,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TeamInvitationRecord {
    pub id: String,
    pub email: String,
    pub role: String,
    pub created_at: u64,
}

impl From<plec_sync::TeamInvitation> for TeamInvitationRecord {
    fn from(invitation: plec_sync::TeamInvitation) -> Self {
        Self {
            id: invitation.id,
            email: invitation.email,
            role: invitation.role,
            created_at: invitation.created_at,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LinkRecord {
    pub server: String,
    pub space_id: String,
    pub user_id: String,
}

impl From<Link> for LinkRecord {
    fn from(link: Link) -> Self {
        Self {
            server: link.server,
            space_id: link.space_id,
            user_id: link.user_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PresenceRecord {
    pub client_id: String,
    pub user_id: String,
    pub name: String,
    pub color: String,
    pub object_id: Option<String>,
    pub editing: bool,
}

impl From<Presence> for PresenceRecord {
    fn from(presence: Presence) -> Self {
        Self {
            client_id: presence.client_id,
            user_id: presence.user_id,
            name: presence.name,
            color: presence.color,
            object_id: presence.object_id,
            editing: presence.editing,
        }
    }
}

impl From<PresenceRecord> for Presence {
    fn from(record: PresenceRecord) -> Self {
        Self {
            client_id: record.client_id,
            user_id: record.user_id,
            name: record.name,
            color: record.color,
            object_id: record.object_id,
            editing: record.editing,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SyncState {
    Offline,
    Connecting,
    Syncing { pending: u64 },
    Synced,
    Error { message: String },
}

impl From<SyncStatus> for SyncState {
    fn from(status: SyncStatus) -> Self {
        match status {
            SyncStatus::Offline => SyncState::Offline,
            SyncStatus::Connecting => SyncState::Connecting,
            SyncStatus::Syncing { pending } => SyncState::Syncing { pending },
            SyncStatus::Synced => SyncState::Synced,
            SyncStatus::Error(message) => SyncState::Error { message },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum SyncPhase {
    Preparing,
    UploadingAttachments,
    SendingDocuments,
    ReceivingDocuments,
    Finishing,
}

#[uniffi::export(foreign)]
pub trait SyncTokens: Send + Sync {
    fn access_token(&self) -> Result<String, SyncFailure>;
    fn refresh(&self) -> Result<String, SyncFailure>;
}

#[uniffi::export(foreign)]
pub trait SyncObserver: Send + Sync {
    fn status_changed(&self, status: SyncState);
    fn presence_changed(&self, members: Vec<PresenceRecord>);
    fn remote_objects_changed(&self, object_ids: Vec<String>);
    fn problems_reported(&self, problems: Vec<String>);
}

#[uniffi::export(foreign)]
pub trait SyncProgress: Send + Sync {
    fn progress(&self, phase: SyncPhase, completed: u64, total: u64);
    fn is_cancelled(&self) -> bool;
}

fn check_cancelled(progress: &dyn SyncProgress) -> Result<(), SyncFailure> {
    if progress.is_cancelled() {
        Err(SyncFailure::Cancelled {
            message: CANCELLED.to_owned(),
        })
    } else {
        Ok(())
    }
}

struct TokenBridge {
    tokens: Arc<dyn SyncTokens>,
}

impl TokenProvider for TokenBridge {
    fn access_token(&self) -> Result<String, SyncError> {
        Ok(self.tokens.access_token()?)
    }

    fn refresh(&self) -> Result<String, SyncError> {
        Ok(self.tokens.refresh()?)
    }
}

struct ObserverBridge {
    observer: Arc<dyn SyncObserver>,
}

impl SessionObserver for ObserverBridge {
    fn status_changed(&self, status: SyncStatus) {
        self.observer.status_changed(status.into());
    }

    fn presence_changed(&self, members: Vec<Presence>) {
        self.observer
            .presence_changed(members.into_iter().map(Into::into).collect());
    }

    fn remote_objects_changed(&self, object_ids: Vec<String>) {
        self.observer.remote_objects_changed(object_ids);
    }

    fn problems_reported(&self, problems: Vec<String>) {
        self.observer.problems_reported(problems);
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn authorized<T>(
    tokens: &dyn SyncTokens,
    call: impl Fn(&str) -> Result<T, SyncError>,
) -> Result<T, SyncFailure> {
    let token = tokens.access_token()?;
    match call(&token) {
        Err(SyncError::Unauthorized) => Ok(call(&tokens.refresh()?)?),
        other => Ok(other?),
    }
}

#[uniffi::export]
pub fn default_sync_server() -> String {
    std::env::var(SYNC_SERVER_VARIABLE)
        .ok()
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| DEFAULT_SYNC_SERVER.to_owned())
}

#[uniffi::export]
pub fn sync_link(space_path: String) -> Option<LinkRecord> {
    existing_link(Path::new(&space_path))
        .ok()
        .flatten()
        .map(Into::into)
}

#[derive(uniffi::Object)]
pub struct SyncAccount {
    api: Api,
}

#[uniffi::export]
impl SyncAccount {
    #[uniffi::constructor]
    pub fn new(server: String) -> Arc<Self> {
        Arc::new(Self {
            api: Api { server },
        })
    }

    pub fn server(&self) -> String {
        self.api.server.clone()
    }

    pub fn sign_in_url(&self, state: String) -> String {
        self.api.sign_in_url(&state)
    }

    pub fn team_page_url(&self) -> String {
        self.api.team_page_url()
    }

    pub fn exchange(&self, code: String) -> Result<TokensRecord, SyncFailure> {
        Ok(self.api.exchange(&code)?.into())
    }

    pub fn refresh(&self, refresh_token: String) -> Result<TokensRecord, SyncFailure> {
        Ok(self.api.refresh(&refresh_token)?.into())
    }

    pub fn sign_out(&self, access_token: String) -> Result<(), SyncFailure> {
        Ok(self.api.sign_out(&access_token)?)
    }

    pub fn me(&self, access_token: String) -> Result<MeRecord, SyncFailure> {
        let (user, teams) = self.api.me(&access_token)?;
        Ok(MeRecord {
            user: user.into(),
            teams: teams.into_iter().map(Into::into).collect(),
        })
    }

    pub fn create_team(
        &self,
        access_token: String,
        name: String,
    ) -> Result<TeamRecord, SyncFailure> {
        let name = name.trim().to_owned();
        if name.is_empty() {
            return Err(SyncFailure::InvalidArgument {
                message: "The team needs a name".to_owned(),
            });
        }
        self.api
            .create_team(&access_token, &name)
            .map(Into::into)
            .map_err(team_failure)
    }

    pub fn invitations(&self, access_token: String) -> Result<Vec<InvitationRecord>, SyncFailure> {
        self.api
            .invitations(&access_token)
            .map(|invitations| invitations.into_iter().map(Into::into).collect())
            .map_err(team_failure)
    }

    pub fn accept_invitation(
        &self,
        access_token: String,
        invitation_id: String,
    ) -> Result<TeamRecord, SyncFailure> {
        self.api
            .accept_invitation(&access_token, &invitation_id)
            .map(Into::into)
            .map_err(team_failure)
    }

    pub fn decline_invitation(
        &self,
        access_token: String,
        invitation_id: String,
    ) -> Result<(), SyncFailure> {
        self.api
            .decline_invitation(&access_token, &invitation_id)
            .map_err(team_failure)
    }

    pub fn team_members(
        &self,
        access_token: String,
        team_id: String,
    ) -> Result<Vec<MemberRecord>, SyncFailure> {
        self.api
            .team_members(&access_token, &team_id)
            .map(|members| members.into_iter().map(Into::into).collect())
            .map_err(team_failure)
    }

    pub fn remove_member(
        &self,
        access_token: String,
        team_id: String,
        user_id: String,
    ) -> Result<(), SyncFailure> {
        self.api
            .remove_member(&access_token, &team_id, &user_id)
            .map_err(team_failure)
    }

    pub fn leave_team(&self, access_token: String, team_id: String) -> Result<(), SyncFailure> {
        self.api
            .leave_team(&access_token, &team_id)
            .map_err(team_failure)
    }

    pub fn team_invitations(
        &self,
        access_token: String,
        team_id: String,
    ) -> Result<Vec<TeamInvitationRecord>, SyncFailure> {
        self.api
            .team_invitations(&access_token, &team_id)
            .map(|invitations| invitations.into_iter().map(Into::into).collect())
            .map_err(team_failure)
    }

    pub fn invite(
        &self,
        access_token: String,
        team_id: String,
        emails: Vec<String>,
        role: Option<String>,
    ) -> Result<Vec<TeamInvitationRecord>, SyncFailure> {
        let emails: Vec<String> = emails
            .iter()
            .map(|email| email.trim().to_owned())
            .filter(|email| !email.is_empty())
            .collect();
        if emails.is_empty() {
            return Err(SyncFailure::InvalidArgument {
                message: "Enter at least one email address".to_owned(),
            });
        }
        self.api
            .invite(&access_token, &team_id, &emails, role.as_deref())
            .map(|invitations| invitations.into_iter().map(Into::into).collect())
            .map_err(team_failure)
    }

    pub fn revoke_invitation(
        &self,
        access_token: String,
        team_id: String,
        invitation_id: String,
    ) -> Result<(), SyncFailure> {
        self.api
            .revoke_invitation(&access_token, &team_id, &invitation_id)
            .map_err(team_failure)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WaitLimits {
    pub offline: Duration,
    pub stall: Duration,
}

impl Default for WaitLimits {
    fn default() -> Self {
        Self {
            offline: OFFLINE_LIMIT,
            stall: STALL_LIMIT,
        }
    }
}

#[derive(Default)]
struct Watch {
    status: Option<SyncStatus>,
    received: HashSet<String>,
    revision: u64,
}

#[derive(Default)]
struct Waiter {
    watch: Mutex<Watch>,
    changed: Condvar,
}

impl Waiter {
    fn touch(&self, change: impl FnOnce(&mut Watch)) {
        let mut watch = lock(&self.watch);
        change(&mut watch);
        watch.revision += 1;
        self.changed.notify_all();
    }
}

impl SessionObserver for Waiter {
    fn status_changed(&self, status: SyncStatus) {
        self.touch(|watch| watch.status = Some(status));
    }

    fn presence_changed(&self, _members: Vec<Presence>) {}

    fn remote_objects_changed(&self, object_ids: Vec<String>) {
        self.touch(|watch| watch.received.extend(object_ids));
    }
}

struct Snapshot {
    status: Option<SyncStatus>,
    received: u64,
}

struct Headway {
    offline_since: Option<Instant>,
    last_progress: Instant,
    pending: Option<u64>,
    received: u64,
}

impl Headway {
    fn new(now: Instant) -> Self {
        Self {
            offline_since: Some(now),
            last_progress: now,
            pending: None,
            received: 0,
        }
    }

    fn observe(&mut self, snapshot: &Snapshot, now: Instant) {
        if let Some(SyncStatus::Syncing { pending }) = snapshot.status {
            self.offline_since = None;
            if self.pending.is_none_or(|before| pending < before) {
                self.last_progress = now;
            }
            self.pending = Some(pending);
        } else {
            self.offline_since.get_or_insert(now);
        }
        if snapshot.received > self.received {
            self.received = snapshot.received;
            self.last_progress = now;
        }
    }

    fn verdict(&self, limits: WaitLimits, now: Instant) -> Result<(), SyncFailure> {
        if self
            .offline_since
            .is_some_and(|since| now.duration_since(since) > limits.offline)
        {
            return Err(SyncFailure::Network {
                message: UNREACHABLE.to_owned(),
            });
        }
        if now.duration_since(self.last_progress) > limits.stall {
            return Err(SyncFailure::Network {
                message: STALLED.to_owned(),
            });
        }
        Ok(())
    }
}

fn wait_until_synced(
    waiter: &Waiter,
    limits: WaitLimits,
    progress: &dyn SyncProgress,
    mut report: impl FnMut(&Snapshot),
) -> Result<(), SyncFailure> {
    let mut seen_revision = u64::MAX;
    let mut headway = Headway::new(Instant::now());
    loop {
        let snapshot = {
            let watch = lock(&waiter.watch);
            let watch = if watch.revision == seen_revision {
                waiter
                    .changed
                    .wait_timeout(watch, WAIT_STEP)
                    .unwrap_or_else(PoisonError::into_inner)
                    .0
            } else {
                watch
            };
            seen_revision = watch.revision;
            Snapshot {
                status: watch.status.clone(),
                received: watch.received.len() as u64,
            }
        };
        report(&snapshot);
        match snapshot.status {
            Some(SyncStatus::Synced) => return Ok(()),
            Some(SyncStatus::Error(message)) => return Err(status_failure(message)),
            _ => {}
        }
        check_cancelled(progress)?;
        let now = Instant::now();
        headway.observe(&snapshot, now);
        headway.verdict(limits, now)?;
    }
}

fn shared_object_count(store: &SyncStore) -> u64 {
    let Ok(Some(state)) = store.load_doc(SPACE_DOC) else {
        return 0;
    };
    let Ok(update) = Update::decode_v1(&state) else {
        return 0;
    };
    let doc = new_doc();
    if doc.transact_mut().apply_update(update).is_err() {
        return 0;
    }
    object_entries(&doc)
        .iter()
        .filter(|(_, entry)| !entry.trashed)
        .count() as u64
}

fn sync_folder(space_root: &Path) -> PathBuf {
    space_root.join(core::vault::PLEC_FOLDER).join("sync")
}

fn has_content(folder: &Path) -> Result<bool, SyncFailure> {
    match fs::read_dir(folder) {
        Ok(entries) => Ok(entries.filter_map(Result::ok).any(|entry| {
            let name = entry.file_name();
            !IGNORED_ENTRIES.contains(&name.to_string_lossy().as_ref())
        })),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error.into()),
    }
}

fn entry_names(folder: &Path) -> HashSet<OsString> {
    fs::read_dir(folder)
        .map(|entries| {
            entries
                .filter_map(Result::ok)
                .map(|entry| entry.file_name())
                .collect()
        })
        .unwrap_or_default()
}

struct JoinedFolder {
    path: PathBuf,
    created: bool,
    existing: HashSet<OsString>,
    kept: bool,
}

impl JoinedFolder {
    fn new(path: PathBuf) -> Self {
        Self {
            created: !path.exists(),
            existing: entry_names(&path),
            path,
            kept: false,
        }
    }
}

impl Drop for JoinedFolder {
    fn drop(&mut self) {
        if self.kept {
            return;
        }
        if self.created {
            let _ = fs::remove_dir_all(&self.path);
            return;
        }
        let Ok(entries) = fs::read_dir(&self.path) else {
            return;
        };
        for entry in entries.filter_map(Result::ok) {
            if self.existing.contains(&entry.file_name()) {
                continue;
            }
            let _ = match entry.file_type() {
                Ok(kind) if kind.is_dir() => fs::remove_dir_all(entry.path()),
                _ => fs::remove_file(entry.path()),
            };
        }
    }
}

#[derive(uniffi::Object)]
pub struct SyncSpaces {
    api: Api,
    client_id: String,
    limits: WaitLimits,
}

impl SyncSpaces {
    pub fn with_wait_limits(server: String, client_id: String, limits: WaitLimits) -> Arc<Self> {
        Arc::new(Self {
            api: Api { server },
            client_id,
            limits,
        })
    }

    fn session_config(&self, space_id: &str, user: PresenceRecord) -> SessionConfig {
        let mut user: Presence = user.into();
        user.client_id = self.client_id.clone();
        user.object_id = None;
        user.editing = false;
        SessionConfig {
            server: self.api.server.clone(),
            space_id: space_id.to_owned(),
            client_id: self.client_id.clone(),
            user,
            api: self.api.clone(),
        }
    }

    fn stage_share(
        &self,
        workspace: &Arc<core::Workspace>,
        space: &SharedSpaceRecord,
        user_id: &str,
        tokens: &dyn SyncTokens,
        progress: &dyn SyncProgress,
    ) -> Result<u64, SyncFailure> {
        let store = SyncStore::open(workspace.root())?;
        store.set_link(&Link {
            server: self.api.server.clone(),
            space_id: space.id.clone(),
            user_id: user_id.to_owned(),
        })?;
        let mut bridge = Bridge::new(workspace.clone(), store.clone())?;
        let mut updates = bridge.seed_from_files()?;
        let attachments = bridge.local_attachment_changes()?;
        let attachment_total = attachments.len() as u64;
        for (index, (relative, absolute)) in attachments.into_iter().enumerate() {
            check_cancelled(progress)?;
            progress.progress(
                SyncPhase::UploadingAttachments,
                index as u64,
                attachment_total,
            );
            let entry = authorized(tokens, |token| {
                self.api.upload_attachment(token, &space.id, &absolute)
            })?;
            updates.extend(bridge.attachment_uploaded(&relative, &entry)?);
        }
        if attachment_total > 0 {
            progress.progress(
                SyncPhase::UploadingAttachments,
                attachment_total,
                attachment_total,
            );
        }
        let mut request_id = store
            .pending()?
            .iter()
            .map(|(id, _, _)| id + 1)
            .max()
            .unwrap_or(1);
        for update in updates {
            for piece in split_update(&update.update, LARGEST_PUSH_BYTES)? {
                store.append_pending(request_id, &update.doc_id, &piece)?;
                request_id += 1;
            }
        }
        if bridge.has_plans() {
            bridge.persist()?;
        } else {
            bridge.save_dirty()?;
        }
        Ok(store.pending()?.len() as u64)
    }

    fn upload_share(
        &self,
        workspace: &Arc<core::Workspace>,
        space: &SharedSpaceRecord,
        user: PresenceRecord,
        tokens: Arc<dyn SyncTokens>,
        progress: &dyn SyncProgress,
    ) -> Result<(), SyncFailure> {
        check_cancelled(progress)?;
        let total = self.stage_share(workspace, space, &user.user_id, tokens.as_ref(), progress)?;
        progress.progress(SyncPhase::SendingDocuments, 0, total);
        let waiter = Arc::new(Waiter::default());
        let session = Session::start(
            workspace.clone(),
            self.session_config(&space.id, user),
            Arc::new(TokenBridge { tokens }),
            waiter.clone(),
        )?;
        let outcome = wait_until_synced(&waiter, self.limits, progress, |snapshot| {
            let sent = match snapshot.status {
                Some(SyncStatus::Syncing { pending }) => total.saturating_sub(pending),
                Some(SyncStatus::Synced) => total,
                _ => return,
            };
            progress.progress(SyncPhase::SendingDocuments, sent.min(total), total);
        });
        session.stop();
        outcome?;
        progress.progress(SyncPhase::Finishing, total, total);
        Ok(())
    }
}

#[uniffi::export]
impl SyncSpaces {
    #[uniffi::constructor]
    pub fn new(server: String, client_id: String) -> Arc<Self> {
        Self::with_wait_limits(server, client_id, WaitLimits::default())
    }

    pub fn list(&self, access_token: String) -> Result<Vec<SharedSpaceRecord>, SyncFailure> {
        Ok(self
            .api
            .spaces(&access_token)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn members(
        &self,
        access_token: String,
        space_id: String,
    ) -> Result<Vec<MemberRecord>, SyncFailure> {
        Ok(self
            .api
            .members(&access_token, &space_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn share(
        &self,
        workspace: Arc<Workspace>,
        org_id: String,
        name: String,
        user: PresenceRecord,
        tokens: Arc<dyn SyncTokens>,
        progress: Arc<dyn SyncProgress>,
    ) -> Result<SharedSpaceRecord, SyncFailure> {
        let workspace = workspace.core().clone();
        if existing_link(workspace.root())?.is_some() {
            return Err(SyncFailure::InvalidArgument {
                message: "This space is already shared".to_owned(),
            });
        }
        let name = name.trim().to_owned();
        if name.is_empty() {
            return Err(SyncFailure::InvalidArgument {
                message: "The shared space needs a name".to_owned(),
            });
        }
        check_cancelled(progress.as_ref())?;
        progress.progress(SyncPhase::Preparing, 0, 0);
        let space: SharedSpaceRecord = authorized(tokens.as_ref(), |token| {
            self.api.create_space(token, &org_id, &name)
        })?
        .into();
        match self.upload_share(&workspace, &space, user, tokens.clone(), progress.as_ref()) {
            Ok(()) => Ok(space),
            Err(failure) => {
                let _ = fs::remove_dir_all(sync_folder(workspace.root()));
                let _ = authorized(tokens.as_ref(), |token| {
                    self.api.delete_space(token, &space.id)
                });
                Err(failure)
            }
        }
    }

    pub fn join(
        &self,
        space_id: String,
        folder: String,
        user: PresenceRecord,
        tokens: Arc<dyn SyncTokens>,
        progress: Arc<dyn SyncProgress>,
    ) -> Result<String, SyncFailure> {
        let path = PathBuf::from(&folder);
        if has_content(&path)? {
            return Err(SyncFailure::InvalidArgument {
                message: "Choose an empty folder for the team space".to_owned(),
            });
        }
        check_cancelled(progress.as_ref())?;
        progress.progress(SyncPhase::Preparing, 0, 0);
        let mut joined = JoinedFolder::new(path);
        let workspace = core::Workspace::open(&joined.path, core::Language::system())?;
        let store = SyncStore::open(workspace.root())?;
        store.set_link(&Link {
            server: self.api.server.clone(),
            space_id: space_id.clone(),
            user_id: user.user_id.clone(),
        })?;
        let waiter = Arc::new(Waiter::default());
        let session = Session::start(
            workspace.clone(),
            self.session_config(&space_id, user),
            Arc::new(TokenBridge { tokens }),
            waiter.clone(),
        )?;
        let outcome = wait_until_synced(&waiter, self.limits, progress.as_ref(), |snapshot| {
            let total = shared_object_count(&store);
            progress.progress(
                SyncPhase::ReceivingDocuments,
                snapshot.received.min(total),
                total,
            );
        });
        session.stop();
        outcome?;
        let total = shared_object_count(&store);
        progress.progress(SyncPhase::Finishing, total, total);
        joined.kept = true;
        Ok(workspace.root().display().to_string())
    }
}

#[derive(uniffi::Object)]
pub struct SyncSession {
    session: Mutex<Option<Session>>,
}

#[uniffi::export]
impl SyncSession {
    #[uniffi::constructor]
    pub fn start(
        workspace: Arc<Workspace>,
        client_id: String,
        user: PresenceRecord,
        tokens: Arc<dyn SyncTokens>,
        observer: Arc<dyn SyncObserver>,
    ) -> Result<Arc<Self>, SyncFailure> {
        let workspace = workspace.core().clone();
        let link =
            existing_link(workspace.root())?.ok_or_else(|| SyncFailure::InvalidArgument {
                message: "This space is not shared".to_owned(),
            })?;
        let mut user: Presence = user.into();
        user.client_id = client_id.clone();
        user.object_id = None;
        user.editing = false;
        let config = SessionConfig {
            server: link.server.clone(),
            space_id: link.space_id,
            client_id,
            user,
            api: Api {
                server: link.server,
            },
        };
        let session = Session::start(
            workspace,
            config,
            Arc::new(TokenBridge { tokens }),
            Arc::new(ObserverBridge { observer }),
        )?;
        Ok(Arc::new(Self {
            session: Mutex::new(Some(session)),
        }))
    }

    pub fn set_viewing(&self, object_id: Option<String>) {
        if let Some(session) = lock(&self.session).as_ref() {
            session.set_viewing(object_id);
        }
    }

    pub fn set_editing(&self, editing: bool) {
        if let Some(session) = lock(&self.session).as_ref() {
            session.set_editing(editing);
        }
    }

    pub fn status(&self) -> SyncState {
        lock(&self.session)
            .as_ref()
            .map_or(SyncState::Offline, |session| session.status().into())
    }

    pub fn stop(&self) {
        let session = lock(&self.session).take();
        if let Some(session) = session {
            session.stop();
        }
    }
}
