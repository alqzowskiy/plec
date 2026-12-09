pub mod diff;
pub mod doc;
pub mod protocol;
pub mod store;

use thiserror::Error;

pub use protocol::{Message, PROTOCOL_VERSION, ProtocolError, RemoteUpdate};
pub use store::{Link, SyncStore};

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum SyncError {
    #[error("io error: {0}")]
    Io(String),
    #[error("protocol error: {0}")]
    Protocol(#[from] ProtocolError),
    #[error("parse error: {0}")]
    Parse(String),
}

impl From<std::io::Error> for SyncError {
    fn from(error: std::io::Error) -> Self {
        SyncError::Io(error.to_string())
    }
}
