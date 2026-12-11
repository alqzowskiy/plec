macro_rules! mirror_enum {
    ($mirror:ident, $origin:ty, [$($variant:ident),+ $(,)?]) => {
        impl From<$origin> for $mirror {
            fn from(value: $origin) -> Self {
                match value {
                    $(<$origin>::$variant => $mirror::$variant,)+
                }
            }
        }

        impl From<$mirror> for $origin {
            fn from(value: $mirror) -> Self {
                match value {
                    $($mirror::$variant => <$origin>::$variant,)+
                }
            }
        }
    };
}

mod board;
mod error;
mod functions;
mod project;
mod space;
mod sync;
mod types;
mod updates;
mod workspace;

pub use board::{
    BoardCard, BoardDocument, BoardEdge, BoardMetrics, BoardNode, BoardNodeKind, board_metrics,
    new_board_element_id,
};
pub use error::{PlecFailure, PlecOutcome};
pub use functions::{
    agent_configuration_snippet, agent_statuses, apply_agent_connection, core_version, field_specs,
    fold_into_body, forget_space, found_space_folders, list_spaces, new_space_folder,
    plan_agent_connection, register_space, save_vault_path, saved_vault_path, system_language,
};
pub use project::{
    Freshness, NoteStaleness, ProjectReport, ProjectRootState, ProjectStatus, SourceState,
    StaleReason,
};
pub use space::{
    BuiltinKind, DescriptionSource, FieldDefinition, FieldDraft, FieldPatch, SpaceDescription,
    SpacePreset, SpaceStatus, TypeColor, TypeCount, TypeDefinition, TypeDraft, TypePatch, TypeView,
    humanized_field_name, preset_space_description,
};
pub use sync::{
    InvitationRecord, LinkRecord, MeRecord, MemberRecord, PresenceRecord, SharedSpaceRecord,
    SyncAccount, SyncFailure, SyncObserver, SyncPhase, SyncProgress, SyncSession, SyncSpaces,
    SyncState, SyncTokens, TeamInvitationRecord, TeamRecord, TokensRecord, UserRecord, WaitLimits,
    default_sync_server, sync_link,
};
pub use types::*;
pub use updates::{
    ChangelogRelease, ChangelogSection, ReleaseInfo, check_for_update, download_update,
    is_newer_version, released_changelog,
};
pub use workspace::{PdfDownloadObserver, VaultObserver, Workspace};

uniffi::setup_scaffolding!();
