use plura_core::PluraError;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum PluraFailure {
    #[error("{message}")]
    NotFound { message: String },
    #[error("{message}")]
    InvalidArgument { message: String },
    #[error("{message}")]
    RevisionConflict {
        message: String,
        current_revision: String,
    },
    #[error("{message}")]
    Storage { message: String },
    #[error("{message}")]
    Network { message: String },
}

impl From<PluraError> for PluraFailure {
    fn from(error: PluraError) -> Self {
        let message = error.to_string();
        match error {
            PluraError::NotFound(_) => PluraFailure::NotFound { message },
            PluraError::InvalidArgument(_) => PluraFailure::InvalidArgument { message },
            PluraError::RevisionConflict { current_revision } => PluraFailure::RevisionConflict {
                message,
                current_revision,
            },
            PluraError::Network(_) => PluraFailure::Network { message },
            PluraError::Io(_) | PluraError::Index(_) | PluraError::Parse(_) => {
                PluraFailure::Storage { message }
            }
        }
    }
}

pub type PluraOutcome<T> = Result<T, PluraFailure>;
