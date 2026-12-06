use std::path::{Path, PathBuf};

use plura_core as core;
use plura_core::claude_desktop as claude;
use plura_core::clock::now_timestamp;
use plura_core::settings;

use crate::error::{PluraFailure, PluraOutcome};
use crate::types::{ConnectionPlan, ConnectionStatus, FieldSpec, Language, ObjectType};

#[uniffi::export]
pub fn core_version() -> String {
    core::version().to_owned()
}

#[uniffi::export]
pub fn system_language() -> Language {
    core::Language::system().into()
}

#[uniffi::export]
pub fn field_specs(object_type: ObjectType) -> Vec<FieldSpec> {
    core::schema::field_specs(object_type.into())
        .iter()
        .map(Into::into)
        .collect()
}

#[uniffi::export]
pub fn default_vault_path() -> String {
    settings::default_vault_path().display().to_string()
}

#[uniffi::export]
pub fn saved_vault_path() -> Option<String> {
    settings::load_settings()
        .vault_path
        .map(|path| path.display().to_string())
}

#[uniffi::export]
pub fn save_vault_path(path: String) -> PluraOutcome<()> {
    let mut current = settings::load_settings();
    current.vault_path = Some(PathBuf::from(path));
    Ok(settings::save_settings(&current)?)
}

fn claude_config_file() -> PluraOutcome<PathBuf> {
    claude::default_config_path().ok_or_else(|| PluraFailure::Storage {
        message: "no configuration folder is available on this system".to_owned(),
    })
}

fn entry_for(helper_path: &str, vault_path: &str) -> claude::ServerEntry {
    claude::server_entry(Path::new(helper_path), Path::new(vault_path))
}

#[uniffi::export]
pub fn claude_configuration_snippet(helper_path: String, vault_path: String) -> String {
    claude::configuration_snippet(&entry_for(&helper_path, &vault_path))
}

#[uniffi::export]
pub fn claude_connection_status(
    helper_path: String,
    vault_path: String,
) -> PluraOutcome<ConnectionStatus> {
    let config = claude_config_file()?;
    Ok(ConnectionStatus {
        state: claude::connection_state(&config, &entry_for(&helper_path, &vault_path)).into(),
        config_path: config.display().to_string(),
    })
}

#[uniffi::export]
pub fn plan_claude_connection(
    helper_path: String,
    vault_path: String,
) -> PluraOutcome<ConnectionPlan> {
    let config = claude_config_file()?;
    Ok(claude::plan_connection(&config, &entry_for(&helper_path, &vault_path))?.into())
}

#[uniffi::export]
pub fn apply_claude_connection(plan: ConnectionPlan) -> PluraOutcome<Option<String>> {
    let reviewed = claude::ConnectionPlan {
        config_path: PathBuf::from(plan.config_path),
        config_existed: plan.config_existed,
        before: plan.before,
        after: plan.after,
        diff: Vec::new(),
    };
    let backup = claude::apply_connection(&reviewed, &now_timestamp())?;
    Ok(backup.map(|path| path.display().to_string()))
}
