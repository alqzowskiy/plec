use std::collections::{BTreeSet, HashMap};
use std::env;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{OnceLock, mpsc};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use time::OffsetDateTime;
use time::format_description::well_known::Rfc3339;

use crate::model::{FieldMap, FieldValue, ObjectType};
use crate::schema::FieldKind;
use crate::space::{SpaceDescription, TypeDefinition, resolve_project_root};

pub const SOURCES_FIELD: &str = "sources";
pub const VERIFIED_FIELD: &str = "verified";
pub const GIT_VARIABLE: &str = "PLEC_GIT";

const GIT_TIMEOUT: Duration = Duration::from_secs(10);
const GIT_POLL: Duration = Duration::from_millis(2);
const LARGEST_WALK: usize = 20_000;
const LARGEST_CACHE: usize = 512;
const SHORTEST_COMMIT: usize = 4;
const LONGEST_COMMIT: usize = 64;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Freshness {
    Fresh,
    Stale,
    Unknown,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum StaleReason {
    SourcesChanged,
    NeverVerified,
    UnknownCommit,
    NoSources,
    NoProjectRoot,
    RootUnreachable,
    GitUnavailable,
    NoCommits,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RootState {
    NotSet,
    Missing,
    NotAFolder,
    Ready,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SourceState {
    pub path: String,
    pub changed: Vec<String>,
    pub missing: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct NoteStaleness {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub state: Freshness,
    pub reason: Option<StaleReason>,
    pub verified: Option<String>,
    pub sources: Vec<SourceState>,
}

impl NoteStaleness {
    pub fn is_stale(&self) -> bool {
        self.state == Freshness::Stale
    }

    pub fn source_paths(&self) -> Vec<String> {
        self.sources
            .iter()
            .map(|source| source.path.clone())
            .collect()
    }

    pub fn changed(&self) -> Vec<String> {
        let changed: BTreeSet<&String> = self
            .sources
            .iter()
            .flat_map(|source| &source.changed)
            .collect();
        changed.into_iter().cloned().collect()
    }

    pub fn missing(&self) -> Vec<String> {
        self.sources
            .iter()
            .filter(|source| source.missing)
            .map(|source| source.path.clone())
            .collect()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ProjectStatus {
    pub root: Option<String>,
    pub path: Option<String>,
    pub root_state: RootState,
    pub is_git: bool,
    pub git_available: bool,
    pub head: Option<String>,
    pub branch: Option<String>,
    pub notes: u64,
    pub fresh: u64,
    pub stale: u64,
    pub unknown: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ProjectReport {
    pub status: ProjectStatus,
    pub notes: Vec<NoteStaleness>,
}

impl ProjectReport {
    pub fn note(&self, id: &str) -> Option<&NoteStaleness> {
        self.notes.iter().find(|note| note.id == id)
    }

    pub fn stale_notes(&self) -> Vec<NoteStaleness> {
        self.notes
            .iter()
            .filter(|note| note.is_stale())
            .cloned()
            .collect()
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteSources {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub sources: Vec<String>,
    pub verified: Option<String>,
    pub updated: String,
}

impl NoteSources {
    pub fn from_fields(
        id: &str,
        object_type: &ObjectType,
        title: &str,
        path: &str,
        fields: &FieldMap,
        updated: &str,
    ) -> Self {
        let sources = match fields.get(SOURCES_FIELD) {
            Some(FieldValue::List(items)) => items.clone(),
            Some(FieldValue::Text(text)) => vec![text.clone()],
            _ => Vec::new(),
        };
        let verified = match fields.get(VERIFIED_FIELD) {
            Some(FieldValue::Text(text)) => Some(text.clone()),
            Some(FieldValue::Integer(number)) => Some(number.to_string()),
            _ => None,
        };
        Self {
            id: id.to_owned(),
            object_type: object_type.clone(),
            title: title.to_owned(),
            path: path.to_owned(),
            sources,
            verified,
            updated: updated.to_owned(),
        }
    }
}

pub fn tracks_staleness(definition: &TypeDefinition) -> bool {
    definition
        .field(SOURCES_FIELD)
        .is_some_and(|field| field.kind == FieldKind::List)
        && definition.field(VERIFIED_FIELD).is_some()
}

pub fn tracked_types(description: &SpaceDescription) -> Vec<ObjectType> {
    description
        .types
        .iter()
        .filter(|definition| tracks_staleness(definition))
        .map(|definition| definition.id.clone())
        .collect()
}

pub fn root_state_of(space_root: &Path, stored: Option<&str>) -> (RootState, Option<PathBuf>) {
    let Some(stored) = stored.map(str::trim).filter(|root| !root.is_empty()) else {
        return (RootState::NotSet, None);
    };
    let path = resolve_project_root(space_root, stored);
    let state = if !path.exists() {
        RootState::Missing
    } else if path.is_dir() {
        RootState::Ready
    } else {
        RootState::NotAFolder
    };
    (state, Some(path))
}

pub fn looks_like_commit(text: &str) -> bool {
    (SHORTEST_COMMIT..=LONGEST_COMMIT).contains(&text.len())
        && text.bytes().all(|byte| byte.is_ascii_hexdigit())
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Git {
    program: PathBuf,
}

enum Ran {
    Output(Vec<u8>),
    Refused,
    Unavailable,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Repository {
    Inside(Vec<String>),
    Outside,
    Unavailable,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct Snapshot {
    head: Option<String>,
    branch: Option<String>,
    dirty: BTreeSet<String>,
    untracked: BTreeSet<String>,
}

fn developer_tools_installed() -> bool {
    Command::new("/usr/bin/xcode-select")
        .arg("--print-path")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()
        .filter(|output| output.status.success())
        .map(|output| PathBuf::from(String::from_utf8_lossy(&output.stdout).trim()))
        .is_some_and(|path| path.is_dir())
}

fn runnable(candidate: &Path) -> bool {
    if !candidate.is_file() {
        return false;
    }
    if cfg!(target_os = "macos") && candidate == Path::new("/usr/bin/git") {
        return developer_tools_installed();
    }
    true
}

fn locate_git() -> Option<PathBuf> {
    let name = if cfg!(windows) { "git.exe" } else { "git" };
    let mut candidates: Vec<PathBuf> = env::var_os("PATH")
        .map(|paths| {
            env::split_paths(&paths)
                .map(|folder| folder.join(name))
                .collect()
        })
        .unwrap_or_default();
    for folder in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        candidates.push(Path::new(folder).join(name));
    }
    candidates.into_iter().find(|candidate| runnable(candidate))
}

fn stop(child: &mut Child) {
    let _ = child.kill();
    let _ = child.wait();
}

fn split_paths(bytes: &[u8]) -> BTreeSet<String> {
    bytes
        .split(|byte| *byte == 0)
        .filter(|path| !path.is_empty())
        .map(|path| {
            String::from_utf8_lossy(path)
                .trim_end_matches('/')
                .to_owned()
        })
        .collect()
}

fn parse_status(bytes: &[u8]) -> Snapshot {
    let mut snapshot = Snapshot::default();
    let mut records = bytes
        .split(|byte| *byte == 0)
        .map(|record| String::from_utf8_lossy(record).into_owned());
    let tracked = |path: &str| path.trim_end_matches('/').to_owned();
    while let Some(record) = records.next() {
        if let Some(oid) = record.strip_prefix("# branch.oid ") {
            if oid != "(initial)" {
                snapshot.head = Some(oid.to_owned());
            }
        } else if let Some(name) = record.strip_prefix("# branch.head ") {
            if name != "(detached)" {
                snapshot.branch = Some(name.to_owned());
            }
        } else if let Some(rest) = record.strip_prefix("1 ") {
            if let Some(path) = rest.splitn(8, ' ').nth(7) {
                snapshot.dirty.insert(tracked(path));
            }
        } else if let Some(rest) = record.strip_prefix("2 ") {
            if let Some(path) = rest.splitn(9, ' ').nth(8) {
                snapshot.dirty.insert(tracked(path));
            }
            if let Some(original) = records.next() {
                snapshot.dirty.insert(tracked(&original));
            }
        } else if let Some(rest) = record.strip_prefix("u ") {
            if let Some(path) = rest.splitn(10, ' ').nth(9) {
                snapshot.dirty.insert(tracked(path));
            }
        } else if let Some(path) = record.strip_prefix("? ") {
            snapshot.untracked.insert(tracked(path));
        }
    }
    snapshot
}

impl Git {
    pub fn at(program: impl Into<PathBuf>) -> Self {
        Self {
            program: program.into(),
        }
    }

    pub fn find() -> Option<Self> {
        if let Some(custom) = env::var_os(GIT_VARIABLE) {
            let program = PathBuf::from(custom);
            return program.is_file().then(|| Self::at(program));
        }
        static FOUND: OnceLock<Option<PathBuf>> = OnceLock::new();
        FOUND.get_or_init(locate_git).clone().map(Self::at)
    }

    fn run(&self, directory: &Path, arguments: &[&str]) -> Ran {
        let spawned = Command::new(&self.program)
            .arg("-C")
            .arg(directory)
            .args(arguments)
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("GIT_TERMINAL_PROMPT", "0")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn();
        let Ok(mut child) = spawned else {
            return Ran::Unavailable;
        };
        let Some(mut stdout) = child.stdout.take() else {
            stop(&mut child);
            return Ran::Unavailable;
        };
        let deadline = Instant::now() + GIT_TIMEOUT;
        let (sender, receiver) = mpsc::channel();
        thread::spawn(move || {
            let mut bytes = Vec::new();
            let _ = stdout.read_to_end(&mut bytes);
            let _ = sender.send(bytes);
        });
        let Ok(bytes) = receiver.recv_timeout(GIT_TIMEOUT) else {
            stop(&mut child);
            return Ran::Unavailable;
        };
        loop {
            match child.try_wait() {
                Ok(Some(status)) if status.success() => return Ran::Output(bytes),
                Ok(Some(_)) => return Ran::Refused,
                Ok(None) if Instant::now() < deadline => thread::sleep(GIT_POLL),
                _ => {
                    stop(&mut child);
                    return Ran::Unavailable;
                }
            }
        }
    }

    fn probe(&self, root: &Path) -> Repository {
        match self.run(
            root,
            &["rev-parse", "--is-inside-work-tree", "--show-prefix"],
        ) {
            Ran::Output(bytes) => {
                let text = String::from_utf8_lossy(&bytes);
                let mut lines = text.lines();
                if lines.next().map(str::trim) != Some("true") {
                    return Repository::Outside;
                }
                let prefix = lines
                    .next()
                    .unwrap_or("")
                    .split('/')
                    .filter(|segment| !segment.is_empty())
                    .map(ToOwned::to_owned)
                    .collect();
                Repository::Inside(prefix)
            }
            Ran::Refused => Repository::Outside,
            Ran::Unavailable => Repository::Unavailable,
        }
    }

    fn status(&self, root: &Path) -> Option<Snapshot> {
        match self.run(
            root,
            &[
                "status",
                "--porcelain=v2",
                "--branch",
                "-z",
                "--untracked-files=all",
                "--no-renames",
            ],
        ) {
            Ran::Output(bytes) => Some(parse_status(&bytes)),
            Ran::Refused | Ran::Unavailable => None,
        }
    }

    fn commit(&self, root: &Path, reference: &str) -> Option<String> {
        let wanted = format!("{reference}^{{commit}}");
        match self.run(root, &["rev-parse", "--verify", "--quiet", &wanted]) {
            Ran::Output(bytes) => {
                let found = String::from_utf8_lossy(&bytes).trim().to_owned();
                looks_like_commit(&found).then_some(found)
            }
            Ran::Refused | Ran::Unavailable => None,
        }
    }

    fn changed_between(&self, root: &Path, from: &str, to: &str) -> Option<BTreeSet<String>> {
        match self.run(
            root,
            &[
                "diff",
                "--name-only",
                "--no-renames",
                "--no-relative",
                "-z",
                from,
                to,
                "--",
            ],
        ) {
            Ran::Output(bytes) => Some(split_paths(&bytes)),
            Ran::Refused | Ran::Unavailable => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SourcePattern {
    segments: Vec<String>,
    glob: bool,
}

fn wildcard(pattern: &str, text: &str) -> bool {
    let pattern: Vec<char> = pattern.chars().collect();
    let text: Vec<char> = text.chars().collect();
    let (mut at_pattern, mut at_text) = (0, 0);
    let mut backtrack: Option<(usize, usize)> = None;
    while at_text < text.len() {
        match pattern.get(at_pattern) {
            Some('*') => {
                backtrack = Some((at_pattern, at_text));
                at_pattern += 1;
            }
            Some(&character) if character == '?' || character == text[at_text] => {
                at_pattern += 1;
                at_text += 1;
            }
            _ => match backtrack {
                Some((star, consumed)) => {
                    at_pattern = star + 1;
                    at_text = consumed + 1;
                    backtrack = Some((star, consumed + 1));
                }
                None => return false,
            },
        }
    }
    pattern[at_pattern..]
        .iter()
        .all(|character| *character == '*')
}

fn glob_matches(pattern: &[String], parts: &[&str]) -> bool {
    match pattern.split_first() {
        None => parts.is_empty(),
        Some((first, rest)) if first == "**" => {
            (0..=parts.len()).any(|skipped| glob_matches(rest, &parts[skipped..]))
        }
        Some((first, rest)) => parts
            .split_first()
            .is_some_and(|(part, others)| wildcard(first, part) && glob_matches(rest, others)),
    }
}

impl SourcePattern {
    pub fn parse(root: &Path, source: &str) -> Option<Self> {
        let cleaned = source.trim().replace('\\', "/");
        if cleaned.is_empty() {
            return None;
        }
        let relative = if Path::new(&cleaned).is_absolute() {
            Path::new(&cleaned)
                .strip_prefix(root)
                .ok()?
                .to_string_lossy()
                .replace('\\', "/")
        } else {
            cleaned
        };
        let mut segments: Vec<String> = Vec::new();
        for segment in relative.split('/') {
            match segment {
                "" | "." => {}
                ".." => {
                    segments.pop()?;
                }
                other => segments.push(other.to_owned()),
            }
        }
        let glob = segments.iter().any(|segment| segment.contains(['*', '?']));
        Some(Self { segments, glob })
    }

    pub fn is_glob(&self) -> bool {
        self.glob
    }

    pub fn matches(&self, path: &str) -> bool {
        let parts: Vec<&str> = path.split('/').filter(|part| !part.is_empty()).collect();
        self.matches_parts(&parts)
    }

    fn matches_parts(&self, parts: &[&str]) -> bool {
        if self.glob {
            (1..=parts.len()).any(|end| glob_matches(&self.segments, &parts[..end]))
        } else {
            parts.len() >= self.segments.len()
                && self
                    .segments
                    .iter()
                    .zip(parts)
                    .all(|(segment, part)| segment == part)
        }
    }

    fn within(&self, prefix: &[String]) -> Self {
        Self {
            segments: prefix.iter().chain(&self.segments).cloned().collect(),
            glob: self.glob,
        }
    }

    fn base(&self) -> Vec<String> {
        self.segments
            .iter()
            .take_while(|segment| !segment.contains(['*', '?']))
            .cloned()
            .collect()
    }

    fn location(&self, root: &Path) -> PathBuf {
        self.segments
            .iter()
            .fold(root.to_path_buf(), |path, segment| path.join(segment))
    }
}

fn whole_seconds(moment: SystemTime) -> i64 {
    match moment.duration_since(UNIX_EPOCH) {
        Ok(elapsed) => i64::try_from(elapsed.as_secs()).unwrap_or(i64::MAX),
        Err(before) => -i64::try_from(before.duration().as_secs()).unwrap_or(i64::MAX),
    }
}

fn seconds_of(timestamp: &str) -> i64 {
    OffsetDateTime::parse(timestamp.trim(), &Rfc3339)
        .map(OffsetDateTime::unix_timestamp)
        .unwrap_or(i64::MIN)
}

fn modified_seconds(path: &Path) -> Option<i64> {
    fs::metadata(path)
        .and_then(|metadata| metadata.modified())
        .ok()
        .map(whole_seconds)
}

fn walk_files(root: &Path, start: &[String], visit: &mut dyn FnMut(&str, &Path) -> bool) {
    let first = start
        .iter()
        .fold(root.to_path_buf(), |path, segment| path.join(segment));
    let mut pending: Vec<(PathBuf, String)> = vec![(first, start.join("/"))];
    let mut seen = 0usize;
    while let Some((folder, relative)) = pending.pop() {
        let Ok(entries) = fs::read_dir(&folder) else {
            continue;
        };
        for entry in entries.flatten() {
            seen += 1;
            if seen > LARGEST_WALK {
                return;
            }
            let name = entry.file_name().to_string_lossy().into_owned();
            let path = entry.path();
            let child = if relative.is_empty() {
                name.clone()
            } else {
                format!("{relative}/{name}")
            };
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_dir() {
                if name != ".git" {
                    pending.push((path, child));
                }
            } else if (kind.is_file() || (kind.is_symlink() && path.is_file()))
                && !visit(&child, &path)
            {
                return;
            }
        }
    }
}

#[derive(Default)]
pub struct ProjectCache {
    prefixes: HashMap<PathBuf, Vec<String>>,
    commits: HashMap<(String, String), Option<String>>,
    diffs: HashMap<(String, String), Option<BTreeSet<String>>>,
}

enum Mode {
    Unknown(StaleReason),
    Files,
    Git {
        prefix: Vec<String>,
        snapshot: Snapshot,
    },
}

fn inside_repository_folder(root: &Path) -> bool {
    root.ancestors().any(|folder| folder.join(".git").exists())
}

impl ProjectCache {
    fn mode(&mut self, git: Option<&Git>, root: &Path) -> Mode {
        let Some(git) = git else {
            return if inside_repository_folder(root) {
                Mode::Unknown(StaleReason::GitUnavailable)
            } else {
                Mode::Files
            };
        };
        for _ in 0..2 {
            let prefix = match self.prefixes.get(root) {
                Some(prefix) => prefix.clone(),
                None => match git.probe(root) {
                    Repository::Inside(prefix) => {
                        self.prefixes.insert(root.to_path_buf(), prefix.clone());
                        prefix
                    }
                    Repository::Outside => return Mode::Files,
                    Repository::Unavailable => return Mode::Unknown(StaleReason::GitUnavailable),
                },
            };
            if let Some(snapshot) = git.status(root) {
                return Mode::Git { prefix, snapshot };
            }
            self.prefixes.remove(root);
        }
        Mode::Unknown(StaleReason::GitUnavailable)
    }

    fn trim(&mut self) {
        if self.commits.len() > LARGEST_CACHE {
            self.commits.clear();
        }
        if self.diffs.len() > LARGEST_CACHE {
            self.diffs.clear();
        }
    }

    fn commit(&mut self, git: &Git, root: &Path, reference: &str, head: &str) -> Option<String> {
        let key = (reference.to_lowercase(), head.to_owned());
        if let Some(known) = self.commits.get(&key) {
            return known.clone();
        }
        let found = git.commit(root, reference);
        self.trim();
        self.commits.insert(key, found.clone());
        found
    }

    fn changed_since(
        &mut self,
        git: &Git,
        root: &Path,
        commit: &str,
        head: &str,
    ) -> Option<BTreeSet<String>> {
        if commit == head {
            return Some(BTreeSet::new());
        }
        let key = (commit.to_owned(), head.to_owned());
        if let Some(known) = self.diffs.get(&key) {
            return known.clone();
        }
        let found = git.changed_between(root, commit, head);
        self.trim();
        self.diffs.insert(key, found.clone());
        found
    }
}

struct Judge<'a> {
    root: PathBuf,
    mode: Mode,
    git: Option<&'a Git>,
    files: HashMap<Vec<String>, Vec<(String, i64)>>,
}

fn unique_sources(sources: &[String]) -> Vec<String> {
    let mut unique: Vec<String> = Vec::new();
    for source in sources {
        let cleaned = source.trim();
        if !cleaned.is_empty() && !unique.iter().any(|known| known == cleaned) {
            unique.push(cleaned.to_owned());
        }
    }
    unique
}

fn root_relative(prefix: &[String], path: &str) -> String {
    let parts: Vec<&str> = path.split('/').collect();
    if parts.len() > prefix.len()
        && prefix
            .iter()
            .zip(&parts)
            .all(|(segment, part)| segment == part)
    {
        parts[prefix.len()..].join("/")
    } else {
        path.to_owned()
    }
}

impl Judge<'_> {
    fn files_of(&mut self, pattern: &SourcePattern) -> &[(String, i64)] {
        let key: Vec<String> = pattern
            .segments
            .iter()
            .cloned()
            .chain([pattern.glob.to_string()])
            .collect();
        let root = self.root.clone();
        self.files.entry(key).or_insert_with(|| {
            let mut found: Vec<(String, i64)> = Vec::new();
            let location = pattern.location(&root);
            if !pattern.glob && location.is_file() {
                if let Some(modified) = modified_seconds(&location) {
                    found.push((pattern.segments.join("/"), modified));
                }
                return found;
            }
            let start = if pattern.glob {
                pattern.base()
            } else {
                pattern.segments.clone()
            };
            walk_files(&root, &start, &mut |relative, path| {
                if pattern.matches(relative)
                    && let Some(modified) = modified_seconds(path)
                {
                    found.push((relative.to_owned(), modified));
                }
                true
            });
            found.sort();
            found
        })
    }

    fn is_missing(&mut self, pattern: &SourcePattern) -> bool {
        if pattern.glob {
            self.files_of(pattern).is_empty()
        } else {
            !pattern.location(&self.root).exists()
        }
    }

    fn note(&mut self, cache: &mut ProjectCache, note: &NoteSources) -> NoteStaleness {
        let sources = unique_sources(&note.sources);
        let verified = note
            .verified
            .as_deref()
            .map(str::trim)
            .filter(|verified| !verified.is_empty())
            .map(ToOwned::to_owned);
        let mut judged = NoteStaleness {
            id: note.id.clone(),
            object_type: note.object_type.clone(),
            title: note.title.clone(),
            path: note.path.clone(),
            state: Freshness::Unknown,
            reason: None,
            verified: verified.clone(),
            sources: sources
                .iter()
                .map(|source| SourceState {
                    path: source.clone(),
                    changed: Vec::new(),
                    missing: false,
                })
                .collect(),
        };
        if sources.is_empty() {
            judged.reason = Some(StaleReason::NoSources);
            return judged;
        }
        if let Mode::Unknown(reason) = &self.mode {
            judged.reason = Some(*reason);
            return judged;
        }
        let patterns: Vec<Option<SourcePattern>> = sources
            .iter()
            .map(|source| SourcePattern::parse(&self.root, source))
            .collect();
        for (state, pattern) in judged.sources.iter_mut().zip(&patterns) {
            state.missing = match pattern {
                Some(pattern) => self.is_missing(pattern),
                None => true,
            };
        }
        let updated = seconds_of(&note.updated);
        let verdict = if matches!(self.mode, Mode::Files) {
            for (state, pattern) in judged.sources.iter_mut().zip(&patterns) {
                if let Some(pattern) = pattern {
                    state.changed = self
                        .files_of(pattern)
                        .iter()
                        .filter(|(_, modified)| *modified > updated)
                        .map(|(path, _)| path.clone())
                        .collect();
                }
            }
            None
        } else {
            self.judge_git(cache, &mut judged, &patterns, updated)
        };
        let (state, reason) = verdict.map_or_else(
            || {
                if judged
                    .sources
                    .iter()
                    .any(|source| !source.changed.is_empty())
                {
                    (Freshness::Stale, Some(StaleReason::SourcesChanged))
                } else {
                    (Freshness::Fresh, None)
                }
            },
            |(state, reason)| (state, Some(reason)),
        );
        judged.state = state;
        judged.reason = reason;
        judged
    }

    fn judge_git(
        &self,
        cache: &mut ProjectCache,
        judged: &mut NoteStaleness,
        patterns: &[Option<SourcePattern>],
        updated: i64,
    ) -> Option<(Freshness, StaleReason)> {
        let (Mode::Git { prefix, snapshot }, Some(git)) = (&self.mode, self.git) else {
            let reason = match self.mode {
                Mode::Unknown(reason) => reason,
                Mode::Files | Mode::Git { .. } => StaleReason::GitUnavailable,
            };
            return Some((Freshness::Unknown, reason));
        };
        let Some(head) = snapshot.head.as_deref() else {
            return Some((Freshness::Unknown, StaleReason::NoCommits));
        };
        let Some(verified) = judged.verified.as_deref() else {
            return Some((Freshness::Stale, StaleReason::NeverVerified));
        };
        if !looks_like_commit(verified) {
            return Some((Freshness::Stale, StaleReason::UnknownCommit));
        }
        let Some(commit) = cache.commit(git, &self.root, verified, head) else {
            return Some((Freshness::Stale, StaleReason::UnknownCommit));
        };
        let Some(committed) = cache.changed_since(git, &self.root, &commit, head) else {
            return Some((Freshness::Unknown, StaleReason::GitUnavailable));
        };
        let edited: Vec<&String> = snapshot.dirty.iter().chain(&snapshot.untracked).collect();
        for (state, pattern) in judged.sources.iter_mut().zip(patterns) {
            let Some(pattern) = pattern else {
                continue;
            };
            let tracked = pattern.within(prefix);
            let mut changed: BTreeSet<String> = committed
                .iter()
                .filter(|path| tracked.matches(path))
                .map(|path| root_relative(prefix, path))
                .collect();
            for path in &edited {
                if !tracked.matches(path) {
                    continue;
                }
                let relative = root_relative(prefix, path);
                let location = relative
                    .split('/')
                    .fold(self.root.clone(), |folder, part| folder.join(part));
                if modified_seconds(&location).is_none_or(|modified| modified > updated) {
                    changed.insert(relative);
                }
            }
            state.changed = changed.into_iter().collect();
        }
        None
    }
}

pub fn assess(
    cache: &mut ProjectCache,
    git: Option<&Git>,
    space_root: &Path,
    stored_root: Option<&str>,
    notes: &[NoteSources],
) -> ProjectReport {
    let (root_state, path) = root_state_of(space_root, stored_root);
    let mode = match (&path, root_state) {
        (Some(path), RootState::Ready) => cache.mode(git, path),
        (_, RootState::NotSet) => Mode::Unknown(StaleReason::NoProjectRoot),
        _ => Mode::Unknown(StaleReason::RootUnreachable),
    };
    let (is_git, head, branch) = match &mode {
        Mode::Git { snapshot, .. } => (true, snapshot.head.clone(), snapshot.branch.clone()),
        Mode::Files | Mode::Unknown(_) => (false, None, None),
    };
    let mut judge = Judge {
        root: path.clone().unwrap_or_default(),
        mode,
        git,
        files: HashMap::new(),
    };
    let judged: Vec<NoteStaleness> = notes.iter().map(|note| judge.note(cache, note)).collect();
    let count =
        |wanted: Freshness| judged.iter().filter(|note| note.state == wanted).count() as u64;
    ProjectReport {
        status: ProjectStatus {
            root: stored_root
                .map(str::trim)
                .filter(|root| !root.is_empty())
                .map(ToOwned::to_owned),
            path: path.map(|path| path.display().to_string()),
            root_state,
            is_git,
            git_available: git.is_some(),
            head,
            branch,
            notes: judged.len() as u64,
            fresh: count(Freshness::Fresh),
            stale: count(Freshness::Stale),
            unknown: count(Freshness::Unknown),
        },
        notes: judged,
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HeadLookup {
    Commit(String),
    NoCommits,
    NotRepository,
    GitUnavailable,
}

pub fn head_commit(cache: &mut ProjectCache, git: Option<&Git>, root: &Path) -> HeadLookup {
    match cache.mode(git, root) {
        Mode::Git { snapshot, .. } => snapshot
            .head
            .map_or(HeadLookup::NoCommits, HeadLookup::Commit),
        Mode::Files => HeadLookup::NotRepository,
        Mode::Unknown(_) => HeadLookup::GitUnavailable,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pattern(source: &str) -> SourcePattern {
        SourcePattern::parse(Path::new("/project"), source).expect("pattern")
    }

    #[test]
    fn plain_sources_match_the_file_and_everything_under_a_folder() {
        let file = pattern("./src//main.rs");
        assert!(file.matches("src/main.rs"));
        assert!(!file.matches("src/main.rs.bak"));
        assert!(!file.matches("src"));
        let folder = pattern("crates/plec-core/");
        assert!(folder.matches("crates/plec-core/src/lib.rs"));
        assert!(!folder.matches("crates/plec-core-extra/lib.rs"));
        let everything = pattern(".");
        assert!(everything.matches("README.md"));
        assert_eq!(pattern("a/../b/c.rs"), pattern("b/c.rs"));
        assert_eq!(
            SourcePattern::parse(Path::new("/project"), "../outside.rs"),
            None
        );
        assert_eq!(SourcePattern::parse(Path::new("/project"), "  "), None);
        let root = std::env::temp_dir().join("project");
        let inside = root.join("src").join("a.rs");
        assert_eq!(
            SourcePattern::parse(&root, &inside.to_string_lossy()),
            Some(pattern("src/a.rs"))
        );
        let outside = std::env::temp_dir().join("elsewhere").join("a.rs");
        assert_eq!(
            SourcePattern::parse(&root, &outside.to_string_lossy()),
            None
        );
    }

    #[test]
    fn globs_match_by_segment_and_cover_matched_folders() {
        let rust = pattern("src/**/*.rs");
        assert!(rust.is_glob());
        assert!(rust.matches("src/lib.rs"));
        assert!(rust.matches("src/a/b/c.rs"));
        assert!(!rust.matches("src/a/b/c.swift"));
        assert!(!rust.matches("tests/a.rs"));
        let manifests = pattern("crates/*/Cargo.toml");
        assert!(manifests.matches("crates/core/Cargo.toml"));
        assert!(!manifests.matches("crates/core/sub/Cargo.toml"));
        let crates = pattern("crates/*");
        assert!(crates.matches("crates/core/src/lib.rs"));
        let top = pattern("*.md");
        assert!(top.matches("README.md"));
        assert!(!top.matches("docs/MCP.md"));
        let single = pattern("src/lib?.rs");
        assert!(single.matches("src/lib2.rs"));
        assert!(!single.matches("src/lib22.rs"));
        assert!(wildcard("a*b*c", "aXXbYYc"));
        assert!(!wildcard("a*b*c", "aXXbYY"));
        assert!(wildcard("**", ""));
    }

    #[test]
    fn porcelain_status_is_read_with_branch_and_every_kind_of_entry() {
        let output = [
            "# branch.oid 0123456789abcdef0123456789abcdef01234567",
            "# branch.head main",
            "1 .M N... 100644 100644 100644 aaaa bbbb src/with space.rs",
            "2 R. N... 100644 100644 100644 aaaa bbbb R100 new.rs",
            "old.rs",
            "u UU N... 100644 100644 100644 100644 aaaa bbbb cccc conflict.rs",
            "? notes/new file.md",
            "! ignored.log",
            "",
        ]
        .join("\0");
        let snapshot = parse_status(output.as_bytes());
        assert_eq!(
            snapshot.head.as_deref(),
            Some("0123456789abcdef0123456789abcdef01234567")
        );
        assert_eq!(snapshot.branch.as_deref(), Some("main"));
        let dirty: Vec<&str> = snapshot.dirty.iter().map(String::as_str).collect();
        assert_eq!(
            dirty,
            vec!["conflict.rs", "new.rs", "old.rs", "src/with space.rs"]
        );
        let untracked: Vec<&str> = snapshot.untracked.iter().map(String::as_str).collect();
        assert_eq!(untracked, vec!["notes/new file.md"]);
        let empty = parse_status(b"# branch.oid (initial)\0# branch.head (detached)\0");
        assert_eq!(empty.head, None);
        assert_eq!(empty.branch, None);
    }

    #[test]
    fn commits_must_look_like_hashes() {
        assert!(looks_like_commit("c99c96f"));
        assert!(looks_like_commit(
            "0123456789ABCDEF0123456789abcdef01234567"
        ));
        assert!(!looks_like_commit("abc"));
        assert!(!looks_like_commit("main"));
        assert!(!looks_like_commit("--output=x"));
    }

    #[test]
    fn a_missing_git_program_makes_staleness_unknown_not_an_error() {
        let folder = tempfile::tempdir().expect("tempdir");
        let space = folder.path().join("Space");
        let code = folder.path().join("code");
        fs::create_dir_all(code.join(".git")).expect("repository marker");
        fs::create_dir_all(&space).expect("space");
        fs::write(code.join("main.rs"), "fn main() {}").expect("source");
        let note = NoteSources {
            id: "n1".to_owned(),
            object_type: ObjectType::parse("module").expect("type"),
            title: "Main".to_owned(),
            path: "Modules/Main.md".to_owned(),
            sources: vec!["main.rs".to_owned()],
            verified: Some("c99c96f".to_owned()),
            updated: "2026-12-11T10:00:00Z".to_owned(),
        };
        let missing = Git::at(folder.path().join("no-such-git"));
        let mut cache = ProjectCache::default();
        let report = assess(
            &mut cache,
            Some(&missing),
            &space,
            Some("../code"),
            std::slice::from_ref(&note),
        );
        assert_eq!(report.status.root_state, RootState::Ready);
        assert!(!report.status.is_git);
        assert_eq!(report.notes[0].state, Freshness::Unknown);
        assert_eq!(report.notes[0].reason, Some(StaleReason::GitUnavailable));
        let without = assess(&mut cache, None, &space, Some("../code"), &[note]);
        assert_eq!(without.notes[0].reason, Some(StaleReason::GitUnavailable));
        assert!(!without.status.git_available);
    }

    #[test]
    fn root_relative_paths_drop_the_prefix_of_the_project_inside_the_repository() {
        let prefix = vec!["apps".to_owned(), "web".to_owned()];
        assert_eq!(root_relative(&prefix, "apps/web/src/a.ts"), "src/a.ts");
        assert_eq!(root_relative(&[], "src/a.ts"), "src/a.ts");
    }
}
