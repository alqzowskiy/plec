use std::fs;
use std::path::{Path, PathBuf};

use directories::{ProjectDirs, UserDirs};
use serde::{Deserialize, Serialize};

use crate::error::{PluraError, PluraResult};
use crate::vault::write_atomic;

pub const CONFIG_DIRECTORY_VARIABLE: &str = "PLURA_CONFIG_DIR";
const APPLICATION_NAME: &str = "Plura";
const SETTINGS_FILE_NAME: &str = "settings.json";

const SPACES_FOLDER_NAME: &str = "Plura Spaces";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Space {
    pub name: String,
    pub path: PathBuf,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppSettings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vault_path: Option<PathBuf>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub spaces: Vec<Space>,
}

pub fn space_name_for(path: &Path) -> String {
    path.file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| APPLICATION_NAME.to_owned())
}

impl AppSettings {
    pub fn current_vault(&self) -> PathBuf {
        self.vault_path.clone().unwrap_or_else(default_vault_path)
    }

    pub fn known_spaces(&self) -> Vec<Space> {
        let mut spaces = self.spaces.clone();
        for path in [default_vault_path(), self.current_vault()] {
            if !spaces.iter().any(|space| space.path == path) {
                spaces.push(Space {
                    name: space_name_for(&path),
                    path,
                });
            }
        }
        spaces
    }

    pub fn register_space(&mut self, name: &str, path: &Path) {
        let name = name.trim();
        let name = if name.is_empty() {
            space_name_for(path)
        } else {
            name.to_owned()
        };
        match self.spaces.iter_mut().find(|space| space.path == path) {
            Some(space) => space.name = name,
            None => self.spaces.push(Space {
                name,
                path: path.to_path_buf(),
            }),
        }
    }

    pub fn forget_space(&mut self, path: &Path) {
        self.spaces.retain(|space| space.path != path);
        if self.vault_path.as_deref() == Some(path) {
            self.vault_path = None;
        }
    }
}

pub fn new_space_folder(name: &str) -> PathBuf {
    let parent = default_vault_path()
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."))
        .join(SPACES_FOLDER_NAME);
    let stem = crate::vault::file_stem_for_title(name);
    let first = parent.join(&stem);
    if !first.exists() {
        return first;
    }
    (2u32..)
        .map(|suffix| parent.join(format!("{stem} {suffix}")))
        .find(|candidate| !candidate.exists())
        .unwrap_or(first)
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
            spaces: vec![Space {
                name: "Side project".into(),
                path: directory.path().join("Side"),
            }],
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
    fn spaces_are_registered_renamed_and_forgotten() {
        let mut settings = AppSettings::default();
        let first = PathBuf::from("/tmp/spaces/Thesis");
        let second = PathBuf::from("/tmp/spaces/Side project");
        settings.register_space("Thesis", &first);
        settings.register_space("  ", &second);
        settings.register_space("PhD thesis", &first);
        let names: Vec<&str> = settings
            .spaces
            .iter()
            .map(|space| space.name.as_str())
            .collect();
        assert_eq!(names, vec!["PhD thesis", "Side project"]);

        settings.vault_path = Some(second.clone());
        let known = settings.known_spaces();
        assert_eq!(known.len(), 3);
        assert_eq!(known[2].path, default_vault_path());
        assert_eq!(known[2].name, "Plura");

        settings.forget_space(&second);
        assert_eq!(settings.spaces.len(), 1);
        assert_eq!(settings.vault_path, None);
        assert_eq!(settings.current_vault(), default_vault_path());
    }

    #[test]
    fn current_vault_outside_the_registry_is_still_listed() {
        let settings = AppSettings {
            vault_path: Some(PathBuf::from("/tmp/elsewhere/Notes")),
            spaces: Vec::new(),
        };
        let known = settings.known_spaces();
        assert_eq!(known.len(), 2);
        assert!(known.iter().any(|space| space.name == "Notes"));
    }

    #[test]
    fn new_spaces_live_next_to_the_default_vault() {
        let folder = new_space_folder("Side: project?");
        let name = folder
            .file_name()
            .map(|name| name.to_string_lossy().into_owned());
        assert!(name.is_some_and(|name| name.starts_with("Side project")));
        assert!(
            folder
                .parent()
                .is_some_and(|parent| parent.ends_with("Plura Spaces"))
        );
        assert_eq!(
            folder.parent().and_then(Path::parent),
            default_vault_path().parent()
        );
    }

    #[test]
    fn explicit_vault_path_wins() {
        let explicit = PathBuf::from("/tmp/explicit-vault");
        assert_eq!(resolve_vault_path(Some(explicit.clone())), explicit);
    }
}
