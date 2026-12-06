use plec_core::PlecError;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum PlecFailure {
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

impl From<PlecError> for PlecFailure {
    fn from(error: PlecError) -> Self {
        let message = error.to_string();
        match error {
            PlecError::NotFound(_) => PlecFailure::NotFound { message },
            PlecError::InvalidArgument(_) => PlecFailure::InvalidArgument { message },
            PlecError::RevisionConflict { current_revision } => PlecFailure::RevisionConflict {
                message,
                current_revision,
            },
            PlecError::Network(_) => PlecFailure::Network { message },
            PlecError::Io(_) | PlecError::Index(_) | PlecError::Parse(_) => {
                PlecFailure::Storage { message }
            }
        }
    }
}

pub type PlecOutcome<T> = Result<T, PlecFailure>;
