use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use sha2::{Digest, Sha256};

use crate::model::ObjectType;

pub const BOARDS_FOLDER: &str = "Boards";
pub const ATTACHMENTS_FOLDER: &str = "Attachments";
pub const PLEC_FOLDER: &str = ".plec";
pub const LEGACY_FOLDER: &str = ".plura";
pub const TRASH_FOLDER: &str = "trash";
pub const BACKUPS_FOLDER: &str = "backups";
pub const OBJECT_EXTENSION: &str = "md";
pub const BOARD_EXTENSION: &str = "canvas";
const MAX_STEM_CHARACTERS: usize = 120;
const UNTITLED_STEM: &str = "Untitled";
const RESERVED_WINDOWS_NAMES: [&str; 22] = [
    "con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8",
    "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
];

pub fn is_space_folder(folder: &Path) -> bool {
    folder.join(PLEC_FOLDER).is_dir() || folder.join(LEGACY_FOLDER).is_dir()
}

pub fn adopt_legacy_folder(root: &Path) -> io::Result<()> {
    let current = root.join(PLEC_FOLDER);
    let legacy = root.join(LEGACY_FOLDER);
    if legacy.is_dir() && !current.exists() {
        fs::rename(&legacy, &current)?;
    }
    Ok(())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultFileKind {
    Object(ObjectType),
    Board,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct FileStamp {
    pub size: i64,
    pub modified: i64,
}

#[derive(Clone, Debug)]
pub struct VaultPaths {
    root: PathBuf,
}

impl VaultPaths {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn object_folder(&self, object_type: ObjectType) -> PathBuf {
        self.root.join(object_type.folder())
    }

    pub fn boards_folder(&self) -> PathBuf {
        self.root.join(BOARDS_FOLDER)
    }

    pub fn attachments_folder(&self) -> PathBuf {
        self.root.join(ATTACHMENTS_FOLDER)
    }

    pub fn plec_folder(&self) -> PathBuf {
        self.root.join(PLEC_FOLDER)
    }

    pub fn index_file(&self) -> PathBuf {
        self.plec_folder().join("index.sqlite")
    }

    pub fn config_file(&self) -> PathBuf {
        self.plec_folder().join("config.json")
    }

    pub fn trash_folder(&self) -> PathBuf {
        self.plec_folder().join(TRASH_FOLDER)
    }

    pub fn backups_folder(&self) -> PathBuf {
        self.plec_folder().join(BACKUPS_FOLDER)
    }

    pub fn backup_of(&self, relative: &str) -> PathBuf {
        relative
            .split(['/', '\\'])
            .filter(|segment| !segment.is_empty() && *segment != "." && *segment != "..")
            .fold(self.backups_folder(), |path, segment| path.join(segment))
    }

    pub fn absolute(&self, relative: &str) -> PathBuf {
        relative
            .split('/')
            .filter(|segment| !segment.is_empty())
            .fold(self.root.clone(), |path, segment| path.join(segment))
    }

    pub fn relative(&self, absolute: &Path) -> Option<String> {
        relative_to(&self.root, absolute)
    }

    pub fn ensure_layout(&self) -> io::Result<()> {
        for object_type in ObjectType::ALL {
            fs::create_dir_all(self.object_folder(object_type))?;
        }
        fs::create_dir_all(self.boards_folder())?;
        fs::create_dir_all(self.attachments_folder())?;
        fs::create_dir_all(self.trash_folder())?;
        if !self.config_file().exists() {
            write_atomic(&self.config_file(), b"{\n  \"version\": 1\n}\n")?;
        }
        Ok(())
    }

    pub fn scan(&self) -> io::Result<Vec<(String, FileStamp)>> {
        let mut found = Vec::new();
        for object_type in ObjectType::ALL {
            collect_files(
                &self.root,
                &self.object_folder(object_type),
                OBJECT_EXTENSION,
                &mut found,
            )?;
        }
        collect_files(
            &self.root,
            &self.boards_folder(),
            BOARD_EXTENSION,
            &mut found,
        )?;
        Ok(found)
    }
}

pub fn relative_to(root: &Path, absolute: &Path) -> Option<String> {
    let stripped = absolute.strip_prefix(root).ok()?;
    let segments: Option<Vec<&str>> = stripped
        .components()
        .map(|component| component.as_os_str().to_str())
        .collect();
    let joined = segments?.join("/");
    (!joined.is_empty()).then_some(joined)
}

fn collect_files(
    root: &Path,
    folder: &Path,
    extension: &str,
    found: &mut Vec<(String, FileStamp)>,
) -> io::Result<()> {
    let entries = match fs::read_dir(folder) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    for entry in entries {
        let entry = entry?;
        let name = entry.file_name();
        if name.to_string_lossy().starts_with('.') {
            continue;
        }
        let path = entry.path();
        let metadata = match entry.metadata() {
            Ok(metadata) => metadata,
            Err(_) => continue,
        };
        if metadata.is_dir() {
            collect_files(root, &path, extension, found)?;
        } else if has_extension(&path, extension)
            && let Some(relative) = relative_to(root, &path)
        {
            found.push((relative, stamp_from_metadata(&metadata)));
        }
    }
    Ok(())
}

fn has_extension(path: &Path, extension: &str) -> bool {
    path.extension()
        .and_then(|found| found.to_str())
        .is_some_and(|found| found.eq_ignore_ascii_case(extension))
}

fn stamp_from_metadata(metadata: &fs::Metadata) -> FileStamp {
    let modified = metadata
        .modified()
        .ok()
        .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |duration| duration.as_nanos() as i64);
    FileStamp {
        size: metadata.len() as i64,
        modified,
    }
}

pub fn stamp_of(path: &Path) -> io::Result<FileStamp> {
    fs::metadata(path).map(|metadata| stamp_from_metadata(&metadata))
}

pub fn classify(relative: &str) -> Option<VaultFileKind> {
    let segments: Vec<&str> = relative.split('/').collect();
    if segments.len() < 2 || segments.iter().any(|segment| segment.starts_with('.')) {
        return None;
    }
    let file_name = Path::new(segments.last()?);
    if segments[0].eq_ignore_ascii_case(BOARDS_FOLDER) {
        return has_extension(file_name, BOARD_EXTENSION).then_some(VaultFileKind::Board);
    }
    let object_type = ObjectType::from_folder(segments[0])?;
    has_extension(file_name, OBJECT_EXTENSION).then_some(VaultFileKind::Object(object_type))
}

pub fn stem_of(relative: &str) -> &str {
    let file_name = relative.rsplit('/').next().unwrap_or(relative);
    file_name
        .rsplit_once('.')
        .map_or(file_name, |(stem, _)| stem)
}

pub fn revision_of(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "path has no parent"))?;
    fs::create_dir_all(parent)?;
    let file_name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "path has no file name"))?
        .to_string_lossy();
    let temporary = parent.join(format!(
        ".{file_name}.{}.tmp",
        uuid::Uuid::new_v4().simple()
    ));
    let written = (|| {
        let mut file = fs::File::create(&temporary)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&temporary, path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    written
}

pub fn file_stem_for_title(title: &str) -> String {
    let replaced: String = title
        .chars()
        .map(|character| {
            if is_forbidden_in_file_name(character) {
                ' '
            } else {
                character
            }
        })
        .collect();
    let collapsed = replaced.split_whitespace().collect::<Vec<_>>().join(" ");
    let trimmed = collapsed.trim_matches(['.', ' ']);
    let limited: String = trimmed.chars().take(MAX_STEM_CHARACTERS).collect();
    let limited = limited.trim_end_matches(['.', ' ']);
    if limited.is_empty() {
        UNTITLED_STEM.to_owned()
    } else if RESERVED_WINDOWS_NAMES.contains(&limited.to_lowercase().as_str()) {
        format!("{limited}_")
    } else {
        limited.to_owned()
    }
}

fn is_forbidden_in_file_name(character: char) -> bool {
    character.is_control()
        || matches!(
            character,
            '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '#' | '^' | '[' | ']'
        )
}

pub fn unique_relative_path(
    folder: &str,
    stem: &str,
    extension: &str,
    is_taken: impl Fn(&str) -> bool,
) -> String {
    let first = format!("{folder}/{stem}.{extension}");
    if !is_taken(&first) {
        return first;
    }
    (2u32..)
        .map(|suffix| format!("{folder}/{stem} {suffix}.{extension}"))
        .find(|candidate| !is_taken(candidate))
        .unwrap_or(first)
}

pub fn visible_files_under(folder: &Path) -> io::Result<Vec<PathBuf>> {
    let entries = match fs::read_dir(folder) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(error),
    };
    let mut files = Vec::new();
    for entry in entries {
        let entry = entry?;
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = entry.path();
        if path.is_dir() {
            files.extend(visible_files_under(&path)?);
        } else {
            files.push(path);
        }
    }
    files.sort();
    Ok(files)
}

pub fn extension_of(relative: &str) -> &str {
    let file_name = relative.rsplit('/').next().unwrap_or(relative);
    file_name
        .rsplit_once('.')
        .map_or("", |(_, extension)| extension)
}

pub fn folder_of(relative: &str) -> &str {
    relative.rsplit_once('/').map_or("", |(folder, _)| folder)
}

pub fn is_effectively_empty(root: &Path) -> bool {
    match fs::read_dir(root) {
        Ok(entries) => entries
            .filter_map(Result::ok)
            .all(|entry| entry.file_name().to_string_lossy().starts_with('.')),
        Err(_) => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn revision_is_sha256_of_content() {
        assert_eq!(
            revision_of(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn atomic_write_replaces_content_and_leaves_no_temporary_files() {
        let directory = tempfile::tempdir().expect("tempdir");
        let target = directory.path().join("nested").join("note.md");
        write_atomic(&target, b"first").expect("first write");
        write_atomic(&target, b"second").expect("second write");
        assert_eq!(fs::read(&target).expect("read"), b"second");
        let names: Vec<String> = fs::read_dir(target.parent().expect("parent"))
            .expect("read_dir")
            .filter_map(Result::ok)
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec!["note.md".to_owned()]);
    }

    #[test]
    fn stems_keep_readable_titles() {
        assert_eq!(file_stem_for_title("Главная гипотеза"), "Главная гипотеза");
        assert_eq!(file_stem_for_title("Mode Collapse"), "Mode Collapse");
    }

    #[test]
    fn stems_drop_characters_that_break_files_or_links() {
        assert_eq!(
            file_stem_for_title("Attention: is it [all] you/need?"),
            "Attention is it all you need"
        );
        assert_eq!(file_stem_for_title("  ...  "), "Untitled");
        assert_eq!(file_stem_for_title("CON"), "CON_");
        assert_eq!(file_stem_for_title("trailing dot."), "trailing dot");
    }

    #[test]
    fn long_stems_are_limited() {
        let stem = file_stem_for_title(&"я".repeat(500));
        assert_eq!(stem.chars().count(), MAX_STEM_CHARACTERS);
    }

    #[test]
    fn unique_path_adds_numeric_suffix() {
        let taken = ["Papers/A.md", "Papers/A 2.md"];
        let path =
            unique_relative_path("Papers", "A", "md", |candidate| taken.contains(&candidate));
        assert_eq!(path, "Papers/A 3.md");
    }

    #[test]
    fn classification_follows_folders_and_extensions() {
        assert_eq!(
            classify("Papers/A.md"),
            Some(VaultFileKind::Object(ObjectType::Paper))
        );
        assert_eq!(
            classify("Concepts/sub/B.MD"),
            Some(VaultFileKind::Object(ObjectType::Concept))
        );
        assert_eq!(classify("Boards/P.canvas"), Some(VaultFileKind::Board));
        assert_eq!(classify("Boards/readme.md"), None);
        assert_eq!(classify("Papers/.A.md.tmp"), None);
        assert_eq!(classify(".plec/trash/Papers/A.md"), None);
        assert_eq!(classify("Attachments/a.pdf"), None);
        assert_eq!(classify("A.md"), None);
    }

    #[test]
    fn stem_is_taken_from_last_segment() {
        assert_eq!(stem_of("Papers/sub/Mode Collapse.md"), "Mode Collapse");
        assert_eq!(stem_of("Boards/v1.2.canvas"), "v1.2");
    }

    #[test]
    fn scan_finds_objects_and_boards_recursively() {
        let directory = tempfile::tempdir().expect("tempdir");
        let paths = VaultPaths::new(directory.path());
        paths.ensure_layout().expect("layout");
        write_atomic(&paths.absolute("Papers/A.md"), b"a").expect("write");
        write_atomic(&paths.absolute("Papers/deep/B.md"), b"b").expect("write");
        write_atomic(&paths.absolute("Boards/P.canvas"), b"{}").expect("write");
        write_atomic(&paths.absolute("Attachments/x.pdf"), b"x").expect("write");
        let mut found: Vec<String> = paths
            .scan()
            .expect("scan")
            .into_iter()
            .map(|(relative, _)| relative)
            .collect();
        found.sort();
        assert_eq!(
            found,
            vec!["Boards/P.canvas", "Papers/A.md", "Papers/deep/B.md"]
        );
    }

    #[test]
    fn the_internal_folder_of_an_older_space_is_adopted_once() {
        let directory = tempfile::tempdir().expect("tempdir");
        let root = directory.path();
        assert!(!is_space_folder(root));
        adopt_legacy_folder(root).expect("nothing to adopt");
        assert!(!root.join(PLEC_FOLDER).exists());

        write_atomic(&root.join(LEGACY_FOLDER).join("config.json"), b"old").expect("write");
        assert!(is_space_folder(root));
        adopt_legacy_folder(root).expect("adopt");
        assert!(!root.join(LEGACY_FOLDER).exists());
        assert_eq!(
            fs::read(root.join(PLEC_FOLDER).join("config.json")).expect("read"),
            b"old"
        );
        assert!(is_space_folder(root));

        write_atomic(&root.join(LEGACY_FOLDER).join("config.json"), b"stale").expect("write");
        adopt_legacy_folder(root).expect("current folder wins");
        assert_eq!(
            fs::read(root.join(PLEC_FOLDER).join("config.json")).expect("read"),
            b"old"
        );
        assert!(root.join(LEGACY_FOLDER).is_dir());
    }

    #[test]
    fn a_file_named_like_the_old_folder_is_left_alone() {
        let directory = tempfile::tempdir().expect("tempdir");
        let root = directory.path();
        fs::write(root.join(LEGACY_FOLDER), b"not a folder").expect("write");
        assert!(!is_space_folder(root));
        adopt_legacy_folder(root).expect("nothing to adopt");
        assert!(root.join(LEGACY_FOLDER).is_file());
        assert!(!root.join(PLEC_FOLDER).exists());
    }

    #[test]
    fn emptiness_ignores_hidden_entries() {
        let directory = tempfile::tempdir().expect("tempdir");
        assert!(is_effectively_empty(&directory.path().join("missing")));
        fs::write(directory.path().join(".DS_Store"), b"x").expect("write");
        assert!(is_effectively_empty(directory.path()));
        fs::write(directory.path().join("note.md"), b"x").expect("write");
        assert!(!is_effectively_empty(directory.path()));
    }
}
