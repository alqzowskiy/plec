mod board;
mod error;
mod functions;
mod types;
mod updates;
mod workspace;

pub use board::{
    BoardCard, BoardDocument, BoardEdge, BoardMetrics, BoardNode, BoardNodeKind, board_metrics,
    new_board_element_id,
};
pub use error::{PluraFailure, PluraOutcome};
pub use functions::{
    apply_claude_connection, claude_configuration_snippet, claude_connection_status, core_version,
    default_vault_path, field_specs, forget_space, list_spaces, new_space_folder,
    plan_claude_connection, register_space, save_vault_path, saved_vault_path, system_language,
};
pub use types::*;
pub use updates::{
    ChangelogRelease, ChangelogSection, ReleaseInfo, check_for_update, download_update,
    is_newer_version, released_changelog,
};
pub use workspace::{VaultObserver, Workspace};

uniffi::setup_scaffolding!();
