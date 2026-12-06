use thiserror::Error;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum PlecError {
    #[error("not found: {0}")]
    NotFound(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("revision conflict, current revision is {current_revision}")]
    RevisionConflict { current_revision: String },
    #[error("io error: {0}")]
    Io(String),
    #[error("index error: {0}")]
    Index(String),
    #[error("network error: {0}")]
    Network(String),
    #[error("parse error: {0}")]
    Parse(String),
}

pub type PlecResult<T> = Result<T, PlecError>;

impl PlecError {
    pub fn code(&self) -> &'static str {
        match self {
            PlecError::NotFound(_) => "not_found",
            PlecError::InvalidArgument(_) => "invalid_argument",
            PlecError::RevisionConflict { .. } => "revision_conflict",
            PlecError::Io(_) => "io_error",
            PlecError::Index(_) => "index_error",
            PlecError::Network(_) => "network_error",
            PlecError::Parse(_) => "parse_error",
        }
    }

    pub fn not_found(what: impl Into<String>) -> Self {
        PlecError::NotFound(what.into())
    }

    pub fn invalid(what: impl Into<String>) -> Self {
        PlecError::InvalidArgument(what.into())
    }
}

impl From<std::io::Error> for PlecError {
    fn from(error: std::io::Error) -> Self {
        PlecError::Io(error.to_string())
    }
}

impl From<rusqlite::Error> for PlecError {
    fn from(error: rusqlite::Error) -> Self {
        PlecError::Index(error.to_string())
    }
}

impl From<serde_json::Error> for PlecError {
    fn from(error: serde_json::Error) -> Self {
        PlecError::Parse(error.to_string())
    }
}

impl From<serde_yaml::Error> for PlecError {
    fn from(error: serde_yaml::Error) -> Self {
        PlecError::Parse(error.to_string())
    }
}
