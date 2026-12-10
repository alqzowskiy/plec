pub mod api;
pub mod bridge;
mod client;
pub mod diff;
pub mod doc;
#[cfg(feature = "test-support")]
#[doc(hidden)]
pub mod fake_server;
pub mod protocol;
pub mod session;
pub mod split;
pub mod store;

use plec_core::PlecError;
use thiserror::Error;

pub use api::{Api, Invitation, Member, SharedSpace, Team, TeamInvitation, TeamRef, Tokens, User};
pub use bridge::{Bridge, LocalUpdate};
pub use doc::{AttachmentEntry, DocKind, SpaceEntry};
pub use protocol::{Message, PROTOCOL_VERSION, ProtocolError, RemoteUpdate};
pub use session::{Presence, Session, SessionConfig, SessionObserver, SyncStatus, TokenProvider};
pub use store::{Link, SyncStore};

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum SyncError {
    #[error("io error: {0}")]
    Io(String),
    #[error("protocol error: {0}")]
    Protocol(#[from] ProtocolError),
    #[error("parse error: {0}")]
    Parse(String),
    #[error("document error: {0}")]
    Document(String),
    #[error("workspace error: {0}")]
    Workspace(String),
    #[error("network error: {0}")]
    Network(String),
    #[error("the sign-in has expired")]
    Unauthorized,
    #[error("server error {status}: {message}")]
    Http { status: u16, message: String },
}

impl From<std::io::Error> for SyncError {
    fn from(error: std::io::Error) -> Self {
        SyncError::Io(error.to_string())
    }
}

impl From<PlecError> for SyncError {
    fn from(error: PlecError) -> Self {
        match error {
            PlecError::Parse(message) => SyncError::Parse(message),
            PlecError::Io(message) => SyncError::Io(message),
            other => SyncError::Workspace(other.to_string()),
        }
    }
}
