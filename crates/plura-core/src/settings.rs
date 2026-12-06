use std::fs;
use std::path::{Path, PathBuf};

use directories::{ProjectDirs, UserDirs};
use serde::{Deserialize, Serialize};

use crate::error::{PluraError, PluraResult};
use crate::vault::write_atomic;

pub const CONFIG_DIRECTORY_VARIABLE: &str = "PLURA_CONFIG_DIR";
const APPLICATION_NAME: &str = "Plura";
const SETTINGS_FILE_NAME: &str = "settings.json";

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppSettings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vault_path: Option<PathBuf>,
}

pub fn settings_directory() -> Option<PathBuf> {
    if let Some(overridden) = std::env::var_os(CONFIG_DIRECTORY_VARIABLE)
        && !overridden.is_empty()
    {
        return Some(PathBuf::from(overridden));
    }
    ProjectDirs::from("", "", APPLICATION_NAME)
        .map(|directories| directories.config_dir().to_path_buf())
}

pub fn settings_file() -> Option<PathBuf> {
    settings_directory().map(|directory| directory.join(SETTINGS_FILE_NAME))
}

pub fn load_settings_from(file: &Path) -> AppSettings {
    fs::read_to_string(file)
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

pub fn save_settings_to(file: &Path, settings: &AppSettings) -> PluraResult<()> {
    let mut text = serde_json::to_string_pretty(settings)?;
    text.push('\n');
    write_atomic(file, text.as_bytes())?;
    Ok(())
}

pub fn load_settings() -> AppSettings {
    settings_file().map_or_else(AppSettings::default, |file| load_settings_from(&file))
}

pub fn save_settings(settings: &AppSettings) -> PluraResult<()> {
    let file = settings_file().ok_or_else(|| {
        PluraError::Io("no configuration directory is available on this system".to_owned())
    })?;
    save_settings_to(&file, settings)
}

pub fn default_vault_path() -> PathBuf {
    let documents = UserDirs::new().map(|directories| {
        directories
            .document_dir()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| directories.home_dir().join("Documents"))
    });
    documents
        .unwrap_or_else(|| PathBuf::from("."))
        .join(APPLICATION_NAME)
}

pub fn resolve_vault_path(explicit: Option<PathBuf>) -> PathBuf {
    explicit
        .or_else(|| load_settings().vault_path)
        .unwrap_or_else(default_vault_path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_round_trip_through_a_file() {
        let directory = tempfile::tempdir().expect("tempdir");
        let file = directory.path().join("nested").join("settings.json");
        assert_eq!(load_settings_from(&file), AppSettings::default());
        let settings = AppSettings {
            vault_path: Some(directory.path().join("My Vault")),
        };
        save_settings_to(&file, &settings).expect("save");
        assert_eq!(load_settings_from(&file), settings);
    }

    #[test]
    fn broken_settings_fall_back_to_defaults() {
        let directory = tempfile::tempdir().expect("tempdir");
        let file = directory.path().join("settings.json");
        fs::write(&file, "not json").expect("write");
        assert_eq!(load_settings_from(&file), AppSettings::default());
    }

    #[test]
    fn default_vault_lives_in_a_plura_folder() {
        assert!(default_vault_path().ends_with("Plura"));
    }

    #[test]
    fn explicit_vault_path_wins() {
        let explicit = PathBuf::from("/tmp/explicit-vault");
        assert_eq!(resolve_vault_path(Some(explicit.clone())), explicit);
    }
}
