mod board;
mod error;
mod functions;
mod types;
mod workspace;

pub use board::{
    BoardCard, BoardDocument, BoardEdge, BoardMetrics, BoardNode, BoardNodeKind, board_metrics,
    new_board_element_id,
};
pub use error::{PluraFailure, PluraOutcome};
pub use functions::{
    apply_claude_connection, claude_configuration_snippet, claude_connection_status, core_version,
    default_vault_path, field_specs, plan_claude_connection, save_vault_path, saved_vault_path,
    system_language,
};
pub use types::*;
pub use workspace::{VaultObserver, Workspace};

uniffi::setup_scaffolding!();
