use thiserror::Error;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum PluraError {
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

pub type PluraResult<T> = Result<T, PluraError>;

impl PluraError {
    pub fn code(&self) -> &'static str {
        match self {
            PluraError::NotFound(_) => "not_found",
            PluraError::InvalidArgument(_) => "invalid_argument",
            PluraError::RevisionConflict { .. } => "revision_conflict",
            PluraError::Io(_) => "io_error",
            PluraError::Index(_) => "index_error",
            PluraError::Network(_) => "network_error",
            PluraError::Parse(_) => "parse_error",
        }
    }

    pub fn not_found(what: impl Into<String>) -> Self {
        PluraError::NotFound(what.into())
    }

    pub fn invalid(what: impl Into<String>) -> Self {
        PluraError::InvalidArgument(what.into())
    }
}

impl From<std::io::Error> for PluraError {
    fn from(error: std::io::Error) -> Self {
        PluraError::Io(error.to_string())
    }
}

impl From<rusqlite::Error> for PluraError {
    fn from(error: rusqlite::Error) -> Self {
        PluraError::Index(error.to_string())
    }
}

impl From<serde_json::Error> for PluraError {
    fn from(error: serde_json::Error) -> Self {
        PluraError::Parse(error.to_string())
    }
}

impl From<serde_yaml::Error> for PluraError {
    fn from(error: serde_yaml::Error) -> Self {
        PluraError::Parse(error.to_string())
    }
}
