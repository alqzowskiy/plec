use std::path::{Path, PathBuf};

use plura_core as core;
use plura_core::agents;
use plura_core::clock::now_timestamp;
use plura_core::settings;

use crate::error::{PluraFailure, PluraOutcome};
use crate::types::{
    AgentClient, AgentStatus, ConnectionPlan, FieldSpec, Language, ObjectType, Space,
};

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

#[uniffi::export]
pub fn list_spaces() -> Vec<Space> {
    let current = settings::load_settings();
    let current_vault = current.vault_path.clone();
    current
        .known_spaces()
        .into_iter()
        .map(|space| Space {
            is_current: Some(&space.path) == current_vault.as_ref(),
            is_available: space.path.is_dir(),
            name: space.name,
            path: space.path.display().to_string(),
        })
        .collect()
}

#[uniffi::export]
pub fn found_space_folders() -> Vec<Space> {
    let current = settings::load_settings();
    settings::unregistered_space_folders(&current)
        .into_iter()
        .map(|folder| Space {
            name: settings::space_name_for(&folder),
            path: folder.display().to_string(),
            is_current: false,
            is_available: true,
        })
        .collect()
}

#[uniffi::export]
pub fn register_space(name: String, path: String) -> PluraOutcome<()> {
    let mut current = settings::load_settings();
    current.register_space(&name, Path::new(&path));
    Ok(settings::save_settings(&current)?)
}

#[uniffi::export]
pub fn forget_space(path: String) -> PluraOutcome<()> {
    let mut current = settings::load_settings();
    current.forget_space(Path::new(&path));
    Ok(settings::save_settings(&current)?)
}

#[uniffi::export]
pub fn new_space_folder(name: String) -> String {
    settings::new_space_folder(&name).display().to_string()
}

fn config_file_of(client: agents::AgentClient) -> PluraOutcome<PathBuf> {
    client.config_path().ok_or_else(|| PluraFailure::Storage {
        message: "no home folder is available on this system".to_owned(),
    })
}

fn entry_for(helper_path: &str, vault_path: &str) -> agents::ServerEntry {
    agents::server_entry(Path::new(helper_path), Path::new(vault_path))
}

#[uniffi::export]
pub fn agent_statuses(helper_path: String, vault_path: String) -> Vec<AgentStatus> {
    let entry = entry_for(&helper_path, &vault_path);
    agents::AgentClient::ALL
        .into_iter()
        .filter_map(|client| {
            let config = client.config_path()?;
            Some(AgentStatus {
                client: client.into(),
                name: client.name().to_owned(),
                state: agents::connection_state(client, &config, &entry).into(),
                config_path: config.display().to_string(),
            })
        })
        .collect()
}

#[uniffi::export]
pub fn agent_configuration_snippet(
    client: AgentClient,
    helper_path: String,
    vault_path: String,
) -> String {
    agents::configuration_snippet(client.into(), &entry_for(&helper_path, &vault_path))
}

#[uniffi::export]
pub fn plan_agent_connection(
    client: AgentClient,
    helper_path: String,
    vault_path: String,
) -> PluraOutcome<ConnectionPlan> {
    let client: agents::AgentClient = client.into();
    let config = config_file_of(client)?;
    Ok(agents::plan_connection(client, &config, &entry_for(&helper_path, &vault_path))?.into())
}

#[uniffi::export]
pub fn apply_agent_connection(plan: ConnectionPlan) -> PluraOutcome<Option<String>> {
    let reviewed = agents::ConnectionPlan {
        client: plan.client.into(),
        config_path: PathBuf::from(plan.config_path),
        config_existed: plan.config_existed,
        before: plan.before,
        after: plan.after,
        diff: Vec::new(),
    };
    let backup = agents::apply_connection(&reviewed, &now_timestamp())?;
    Ok(backup.map(|path| path.display().to_string()))
}
