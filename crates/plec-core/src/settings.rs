use std::fs;
use std::path::{Path, PathBuf};

use directories::{ProjectDirs, UserDirs};
use serde::{Deserialize, Serialize};

use crate::error::{PlecError, PlecResult};
use crate::vault::{is_space_folder, write_atomic};

pub const CONFIG_DIRECTORY_VARIABLE: &str = "PLEC_CONFIG_DIR";
const APPLICATION_NAME: &str = "Plec";
const LEGACY_APPLICATION_NAME: &str = "Plura";
const SETTINGS_FILE_NAME: &str = "settings.json";

const SPACES_FOLDER_NAME: &str = "Plec Spaces";
const LEGACY_SPACES_FOLDER_NAME: &str = "Plura Spaces";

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
    pub fn known_spaces(&self) -> Vec<Space> {
        let mut spaces = self.spaces.clone();
        if let Some(path) = &self.vault_path
            && !spaces.iter().any(|space| &space.path == path)
        {
            spaces.push(Space {
                name: space_name_for(path),
                path: path.clone(),
            });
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
            self.vault_path = self.spaces.first().map(|space| space.path.clone());
        }
    }
}

pub fn same_folder(first: &Path, second: &Path) -> bool {
    first == second
        || match (fs::canonicalize(first), fs::canonicalize(second)) {
            (Ok(first), Ok(second)) => first == second,
            _ => false,
        }
}

pub fn find_space(settings: &AppSettings, reference: &str) -> Option<Space> {
    let wanted = reference.trim();
    let spaces = settings.known_spaces();
    spaces
        .iter()
        .find(|space| space.path == Path::new(wanted))
        .or_else(|| {
            spaces
                .iter()
                .find(|space| space.name.to_lowercase() == wanted.to_lowercase())
        })
        .cloned()
}

pub fn name_of_space(settings: &AppSettings, path: &Path) -> String {
    settings
        .known_spaces()
        .into_iter()
        .find(|space| same_folder(&space.path, path))
        .map_or_else(|| space_name_for(path), |space| space.name)
}

pub fn new_space_folder(name: &str) -> PathBuf {
    new_space_folder_in(&spaces_folder(), name)
}

fn new_space_folder_in(parent: &Path, name: &str) -> PathBuf {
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

pub fn save_settings_to(file: &Path, settings: &AppSettings) -> PlecResult<()> {
    let mut text = serde_json::to_string_pretty(settings)?;
    text.push('\n');
    write_atomic(file, text.as_bytes())?;
    Ok(())
}

fn legacy_settings_file() -> Option<PathBuf> {
    if std::env::var_os(CONFIG_DIRECTORY_VARIABLE).is_some_and(|value| !value.is_empty()) {
        return None;
    }
    ProjectDirs::from("", "", LEGACY_APPLICATION_NAME)
        .map(|directories| directories.config_dir().join(SETTINGS_FILE_NAME))
}

pub fn settings_source(current: &Path, legacy: Option<&Path>) -> PathBuf {
    match legacy {
        Some(legacy) if !current.exists() && legacy.exists() => legacy.to_path_buf(),
        _ => current.to_path_buf(),
    }
}

pub fn load_settings() -> AppSettings {
    settings_file().map_or_else(AppSettings::default, |file| {
        load_settings_from(&settings_source(&file, legacy_settings_file().as_deref()))
    })
}

pub fn save_settings(settings: &AppSettings) -> PlecResult<()> {
    let file = settings_file().ok_or_else(|| {
        PlecError::Io("no configuration directory is available on this system".to_owned())
    })?;
    save_settings_to(&file, settings)
}

fn documents_folder() -> PathBuf {
    UserDirs::new()
        .map(|directories| {
            directories
                .document_dir()
                .map(Path::to_path_buf)
                .unwrap_or_else(|| directories.home_dir().join("Documents"))
        })
        .unwrap_or_else(|| PathBuf::from("."))
}

pub fn preferred_spaces_folder(documents: &Path) -> PathBuf {
    let current = documents.join(SPACES_FOLDER_NAME);
    let legacy = documents.join(LEGACY_SPACES_FOLDER_NAME);
    if !current.exists() && legacy.is_dir() {
        legacy
    } else {
        current
    }
}

pub fn spaces_folder() -> PathBuf {
    preferred_spaces_folder(&documents_folder())
}

pub fn unregistered_space_folders(settings: &AppSettings) -> Vec<PathBuf> {
    unregistered_space_folders_in(&documents_folder(), settings)
}

fn unregistered_space_folders_in(documents: &Path, settings: &AppSettings) -> Vec<PathBuf> {
    let mut candidates = vec![
        documents.join(APPLICATION_NAME),
        documents.join(LEGACY_APPLICATION_NAME),
    ];
    for parent in [SPACES_FOLDER_NAME, LEGACY_SPACES_FOLDER_NAME] {
        if let Ok(entries) = fs::read_dir(documents.join(parent)) {
            let mut found: Vec<PathBuf> = entries
                .filter_map(Result::ok)
                .map(|entry| entry.path())
                .collect();
            found.sort();
            candidates.extend(found);
        }
    }
    let known = settings.known_spaces();
    candidates
        .into_iter()
        .filter(|folder| is_space_folder(folder))
        .filter(|folder| !known.iter().any(|space| &space.path == folder))
        .collect()
}

pub fn resolve_vault_path(explicit: Option<PathBuf>) -> Option<PathBuf> {
    explicit.or_else(|| load_settings().vault_path)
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
    fn spaces_are_registered_renamed_and_forgotten() {
        let mut settings = AppSettings::default();
        assert!(settings.known_spaces().is_empty());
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
        assert_eq!(settings.known_spaces().len(), 2);

        settings.forget_space(&second);
        assert_eq!(settings.spaces.len(), 1);
        assert_eq!(settings.vault_path, Some(first.clone()));
        settings.forget_space(&first);
        assert_eq!(settings.vault_path, None);
        assert!(settings.known_spaces().is_empty());
    }

    #[test]
    fn spaces_are_found_by_name_or_folder() {
        let mut settings = AppSettings::default();
        let thesis = PathBuf::from("/tmp/spaces/Thesis folder");
        settings.register_space("Thesis", &thesis);
        assert_eq!(
            find_space(&settings, " thesis ").map(|space| space.path),
            Some(thesis.clone())
        );
        assert_eq!(
            find_space(&settings, "/tmp/spaces/Thesis folder").map(|space| space.name),
            Some("Thesis".to_owned())
        );
        assert_eq!(find_space(&settings, "Other"), None);
        assert_eq!(name_of_space(&settings, &thesis), "Thesis");
        assert_eq!(
            name_of_space(&settings, Path::new("/tmp/Unregistered")),
            "Unregistered"
        );
    }

    #[test]
    fn current_vault_outside_the_registry_is_still_listed() {
        let settings = AppSettings {
            vault_path: Some(PathBuf::from("/tmp/elsewhere/Notes")),
            spaces: Vec::new(),
        };
        let known = settings.known_spaces();
        assert_eq!(known.len(), 1);
        assert_eq!(known[0].name, "Notes");
    }

    #[test]
    fn new_spaces_live_in_the_spaces_folder() {
        let folder = new_space_folder("Side: project?");
        let name = folder
            .file_name()
            .map(|name| name.to_string_lossy().into_owned());
        assert!(name.is_some_and(|name| name.starts_with("Side project")));
        assert_eq!(folder.parent(), Some(spaces_folder().as_path()));
    }

    #[test]
    fn new_spaces_get_a_folder_that_is_not_taken() {
        let directory = tempfile::tempdir().expect("tempdir");
        let parent = directory.path();
        let first = new_space_folder_in(parent, "Side: project?");
        assert_eq!(first, parent.join("Side project"));
        fs::create_dir_all(&first).expect("mkdir");
        assert_eq!(
            new_space_folder_in(parent, "Side project"),
            parent.join("Side project 2")
        );
    }

    #[test]
    fn spaces_folder_keeps_the_old_name_only_while_it_is_the_only_one() {
        let directory = tempfile::tempdir().expect("tempdir");
        let documents = directory.path();
        let current = documents.join("Plec Spaces");
        let legacy = documents.join("Plura Spaces");
        assert_eq!(preferred_spaces_folder(documents), current);

        fs::write(&legacy, b"not a folder").expect("write");
        assert_eq!(preferred_spaces_folder(documents), current);
        fs::remove_file(&legacy).expect("remove");

        fs::create_dir(&legacy).expect("mkdir");
        assert_eq!(preferred_spaces_folder(documents), legacy);
        assert_eq!(
            new_space_folder_in(&preferred_spaces_folder(documents), "Thesis"),
            legacy.join("Thesis")
        );

        fs::create_dir(&current).expect("mkdir");
        assert_eq!(preferred_spaces_folder(documents), current);
    }

    #[test]
    fn settings_are_read_from_the_old_file_until_the_new_one_is_saved() {
        let directory = tempfile::tempdir().expect("tempdir");
        let current = directory.path().join("Plec").join("settings.json");
        let legacy = directory.path().join("Plura").join("settings.json");
        assert_eq!(settings_source(&current, Some(&legacy)), current);
        assert_eq!(settings_source(&current, None), current);

        let earlier = AppSettings {
            vault_path: Some(directory.path().join("Plura")),
            spaces: vec![Space {
                name: "Thesis".into(),
                path: directory.path().join("Plura Spaces").join("Thesis"),
            }],
        };
        save_settings_to(&legacy, &earlier).expect("save");
        assert_eq!(settings_source(&current, Some(&legacy)), legacy);
        assert_eq!(settings_source(&current, None), current);
        assert_eq!(
            load_settings_from(&settings_source(&current, Some(&legacy))),
            earlier
        );

        let mut changed = earlier.clone();
        changed.forget_space(&directory.path().join("Plura Spaces").join("Thesis"));
        save_settings_to(&current, &changed).expect("save");
        assert_eq!(settings_source(&current, Some(&legacy)), current);
        assert_eq!(
            load_settings_from(&settings_source(&current, Some(&legacy))),
            changed
        );
        assert_eq!(load_settings_from(&legacy), earlier);
    }

    #[test]
    fn spaces_made_under_either_name_are_found() {
        let directory = tempfile::tempdir().expect("tempdir");
        let documents = directory.path();
        let default_space = documents.join("Plura");
        let older = documents.join("Plura Spaces").join("Older");
        let newer = documents.join("Plec Spaces").join("Newer");
        let plain = documents.join("Plec Spaces").join("Just a folder");
        fs::create_dir_all(default_space.join(".plura")).expect("mkdir");
        fs::create_dir_all(older.join(".plura")).expect("mkdir");
        fs::create_dir_all(newer.join(".plec")).expect("mkdir");
        fs::create_dir_all(&plain).expect("mkdir");

        let mut settings = AppSettings::default();
        assert_eq!(
            unregistered_space_folders_in(documents, &settings),
            vec![default_space.clone(), newer.clone(), older.clone()]
        );
        settings.register_space("Older", &older);
        settings.vault_path = Some(default_space);
        assert_eq!(
            unregistered_space_folders_in(documents, &settings),
            vec![newer]
        );
    }

    #[test]
    fn explicit_vault_path_wins() {
        let explicit = PathBuf::from("/tmp/explicit-vault");
        assert_eq!(resolve_vault_path(Some(explicit.clone())), Some(explicit));
    }
}
