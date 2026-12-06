use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use directories::BaseDirs;
use serde::Serialize;
use serde_json::{Map, Value, json};

use crate::error::{PluraError, PluraResult};
use crate::vault::write_atomic;

pub const SERVER_KEY: &str = "plura";
const SERVERS_KEY: &str = "mcpServers";
const CLAUDE_FOLDER: &str = "Claude";
const CONFIG_FILE_NAME: &str = "claude_desktop_config.json";

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ServerEntry {
    pub command: String,
    pub args: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ConnectionState {
    ClaudeNotFound,
    NotConnected,
    ConnectedDifferently,
    Connected,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DiffKind {
    Unchanged,
    Added,
    Removed,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct DiffLine {
    pub kind: DiffKind,
    pub text: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConnectionPlan {
    pub config_path: PathBuf,
    pub config_existed: bool,
    pub before: String,
    pub after: String,
    pub diff: Vec<DiffLine>,
}

impl ConnectionPlan {
    pub fn changes_anything(&self) -> bool {
        self.before != self.after
    }
}

pub fn default_config_path() -> Option<PathBuf> {
    BaseDirs::new().map(|directories| {
        directories
            .config_dir()
            .join(CLAUDE_FOLDER)
            .join(CONFIG_FILE_NAME)
    })
}

pub fn server_entry(helper: &Path, vault: &Path) -> ServerEntry {
    ServerEntry {
        command: helper.display().to_string(),
        args: vec!["--vault".to_owned(), vault.display().to_string()],
    }
}

pub fn configuration_snippet(entry: &ServerEntry) -> String {
    let snippet = json!({ SERVERS_KEY: { SERVER_KEY: entry } });
    render(&snippet)
}

fn render(value: &Value) -> String {
    let mut text = serde_json::to_string_pretty(value).unwrap_or_else(|_| "{}".to_owned());
    text.push('\n');
    text
}

fn read_config(config_path: &Path) -> PluraResult<Option<String>> {
    match fs::read_to_string(config_path) {
        Ok(text) => Ok(Some(text)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

fn parse_config(text: &str) -> PluraResult<Map<String, Value>> {
    if text.trim().is_empty() {
        return Ok(Map::new());
    }
    match serde_json::from_str::<Value>(text) {
        Ok(Value::Object(root)) => Ok(root),
        Ok(_) => Err(PluraError::Parse(
            "the Claude Desktop configuration is not a JSON object".to_owned(),
        )),
        Err(error) => Err(PluraError::Parse(format!(
            "the Claude Desktop configuration is not valid JSON: {error}"
        ))),
    }
}

pub fn connection_state(config_path: &Path, entry: &ServerEntry) -> ConnectionState {
    let claude_folder_exists = config_path.parent().is_some_and(Path::is_dir);
    let existing = read_config(config_path)
        .ok()
        .flatten()
        .and_then(|text| parse_config(&text).ok());
    let Some(root) = existing else {
        return if claude_folder_exists {
            ConnectionState::NotConnected
        } else {
            ConnectionState::ClaudeNotFound
        };
    };
    match root
        .get(SERVERS_KEY)
        .and_then(|servers| servers.get(SERVER_KEY))
    {
        None => ConnectionState::NotConnected,
        Some(found) if *found == json!(entry) => ConnectionState::Connected,
        Some(_) => ConnectionState::ConnectedDifferently,
    }
}

pub fn plan_connection(config_path: &Path, entry: &ServerEntry) -> PluraResult<ConnectionPlan> {
    let existing = read_config(config_path)?;
    let before = existing.clone().unwrap_or_default();
    let mut root = parse_config(&before)?;
    let servers = root
        .entry(SERVERS_KEY.to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Value::Object(servers) = servers else {
        return Err(PluraError::Parse(format!(
            "'{SERVERS_KEY}' in the Claude Desktop configuration is not a JSON object"
        )));
    };
    let already_connected = servers.get(SERVER_KEY) == Some(&json!(entry));
    servers.insert(SERVER_KEY.to_owned(), json!(entry));
    let after = if already_connected {
        before.clone()
    } else {
        render(&Value::Object(root))
    };
    Ok(ConnectionPlan {
        config_path: config_path.to_path_buf(),
        config_existed: existing.is_some(),
        diff: line_diff(&before, &after),
        before,
        after,
    })
}

pub fn apply_connection(plan: &ConnectionPlan, backup_label: &str) -> PluraResult<Option<PathBuf>> {
    let current = read_config(&plan.config_path)?;
    if current.clone().unwrap_or_default() != plan.before
        || current.is_some() != plan.config_existed
    {
        return Err(PluraError::invalid(
            "the Claude Desktop configuration changed since it was reviewed, review it again",
        ));
    }
    if !plan.changes_anything() {
        return Ok(None);
    }
    let backup = match current {
        Some(text) => {
            let backup_path = backup_path_for(&plan.config_path, backup_label);
            write_atomic(&backup_path, text.as_bytes())?;
            Some(backup_path)
        }
        None => None,
    };
    write_atomic(&plan.config_path, plan.after.as_bytes())?;
    Ok(backup)
}

fn backup_path_for(config_path: &Path, label: &str) -> PathBuf {
    let safe_label: String = label
        .chars()
        .map(|character| {
            if character.is_ascii_alphanumeric() {
                character
            } else {
                '-'
            }
        })
        .collect();
    config_path.with_file_name(format!("claude_desktop_config.backup-{safe_label}.json"))
}

pub fn line_diff(before: &str, after: &str) -> Vec<DiffLine> {
    let old: Vec<&str> = before.lines().collect();
    let new: Vec<&str> = after.lines().collect();
    let mut common = vec![vec![0usize; new.len() + 1]; old.len() + 1];
    for (old_index, old_line) in old.iter().enumerate().rev() {
        for (new_index, new_line) in new.iter().enumerate().rev() {
            common[old_index][new_index] = if old_line == new_line {
                common[old_index + 1][new_index + 1] + 1
            } else {
                common[old_index + 1][new_index].max(common[old_index][new_index + 1])
            };
        }
    }
    let line = |kind: DiffKind, text: &str| DiffLine {
        kind,
        text: text.to_owned(),
    };
    let mut diff = Vec::with_capacity(old.len().max(new.len()));
    let (mut old_index, mut new_index) = (0usize, 0usize);
    while old_index < old.len() && new_index < new.len() {
        if old[old_index] == new[new_index] {
            diff.push(line(DiffKind::Unchanged, old[old_index]));
            old_index += 1;
            new_index += 1;
        } else if common[old_index + 1][new_index] >= common[old_index][new_index + 1] {
            diff.push(line(DiffKind::Removed, old[old_index]));
            old_index += 1;
        } else {
            diff.push(line(DiffKind::Added, new[new_index]));
            new_index += 1;
        }
    }
    diff.extend(
        old[old_index..]
            .iter()
            .map(|text| line(DiffKind::Removed, text)),
    );
    diff.extend(
        new[new_index..]
            .iter()
            .map(|text| line(DiffKind::Added, text)),
    );
    diff
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXISTING: &str = "{\n  \"mcpServers\": {\n    \"other\": {\n      \"command\": \"/bin/other\",\n      \"args\": [\n        \"--flag\"\n      ]\n    }\n  },\n  \"preferences\": {\n    \"theme\": \"dark\"\n  }\n}\n";

    fn entry() -> ServerEntry {
        server_entry(
            Path::new("/Applications/Plura.app/Contents/Helpers/plura-mcp"),
            Path::new("/Users/someone/Documents/Plura"),
        )
    }

    fn config_in(directory: &Path) -> PathBuf {
        let folder = directory.join("Claude");
        fs::create_dir_all(&folder).expect("mkdir");
        folder.join(CONFIG_FILE_NAME)
    }

    #[test]
    fn connecting_adds_only_the_plura_entry() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        fs::write(&config, EXISTING).expect("write");
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::NotConnected
        );

        let plan = plan_connection(&config, &entry()).expect("plan");
        assert!(plan.changes_anything());
        assert!(plan.diff.iter().all(|line| line.kind != DiffKind::Removed));
        let added: Vec<&str> = plan
            .diff
            .iter()
            .filter(|line| line.kind == DiffKind::Added)
            .map(|line| line.text.trim())
            .collect();
        assert_eq!(added[0], "},");
        assert!(added.contains(&"\"plura\": {"));
        assert!(added.contains(&"\"--vault\","));
        assert_eq!(fs::read_to_string(&config).expect("read"), EXISTING);

        let backup = apply_connection(&plan, "2026-12-06T10:00:00Z")
            .expect("apply")
            .expect("backup is made");
        assert_eq!(
            backup.file_name().and_then(|name| name.to_str()),
            Some("claude_desktop_config.backup-2026-12-06T10-00-00Z.json")
        );
        assert_eq!(fs::read_to_string(&backup).expect("backup"), EXISTING);
        let written: Value =
            serde_json::from_str(&fs::read_to_string(&config).expect("read")).expect("json");
        assert_eq!(written["mcpServers"]["other"]["command"], "/bin/other");
        assert_eq!(written["preferences"]["theme"], "dark");
        assert_eq!(written["mcpServers"]["plura"], json!(entry()));
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::Connected
        );
    }

    #[test]
    fn connecting_twice_changes_nothing() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        fs::write(&config, EXISTING).expect("write");
        let first = plan_connection(&config, &entry()).expect("plan");
        apply_connection(&first, "one").expect("apply");
        let second = plan_connection(&config, &entry()).expect("plan again");
        assert!(!second.changes_anything());
        assert_eq!(apply_connection(&second, "two").expect("apply"), None);
        assert!(
            !config
                .with_file_name("claude_desktop_config.backup-two.json")
                .exists()
        );
    }

    #[test]
    fn missing_config_is_created_without_backup() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        let plan = plan_connection(&config, &entry()).expect("plan");
        assert!(!plan.config_existed);
        assert_eq!(apply_connection(&plan, "label").expect("apply"), None);
        assert_eq!(
            fs::read_to_string(&config).expect("read"),
            configuration_snippet(&entry())
        );
    }

    #[test]
    fn changed_vault_is_reported_and_replaced() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        let old_entry = server_entry(Path::new("/old/plura-mcp"), Path::new("/old/vault"));
        apply_connection(&plan_connection(&config, &old_entry).expect("plan"), "a").expect("apply");
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::ConnectedDifferently
        );
        let plan = plan_connection(&config, &entry()).expect("plan");
        assert!(plan.diff.iter().any(|line| line.kind == DiffKind::Removed));
        apply_connection(&plan, "b").expect("apply");
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::Connected
        );
    }

    #[test]
    fn stale_plan_is_refused() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        fs::write(&config, EXISTING).expect("write");
        let plan = plan_connection(&config, &entry()).expect("plan");
        fs::write(&config, "{}\n").expect("someone else writes");
        let error = apply_connection(&plan, "label").expect_err("stale");
        assert_eq!(error.code(), "invalid_argument");
        assert_eq!(fs::read_to_string(&config).expect("read"), "{}\n");
    }

    #[test]
    fn broken_config_is_never_overwritten() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_in(directory.path());
        for broken in ["{ not json", "[1, 2]", "{\"mcpServers\": []}"] {
            fs::write(&config, broken).expect("write");
            assert!(matches!(
                plan_connection(&config, &entry()),
                Err(PluraError::Parse(_))
            ));
            assert_eq!(fs::read_to_string(&config).expect("read"), broken);
        }
    }

    #[test]
    fn absent_claude_folder_means_claude_is_not_installed() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = directory.path().join("Claude").join(CONFIG_FILE_NAME);
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::ClaudeNotFound
        );
        fs::create_dir_all(config.parent().expect("parent")).expect("mkdir");
        assert_eq!(
            connection_state(&config, &entry()),
            ConnectionState::NotConnected
        );
    }

    #[test]
    fn default_path_points_into_the_claude_folder() {
        let path = default_config_path().expect("config path");
        assert!(path.ends_with("Claude/claude_desktop_config.json"));
    }

    #[test]
    fn diff_marks_replaced_lines() {
        let diff = line_diff("a\nb\nc\n", "a\nx\nc\nd\n");
        let kinds: Vec<(DiffKind, &str)> = diff
            .iter()
            .map(|line| (line.kind, line.text.as_str()))
            .collect();
        assert_eq!(
            kinds,
            vec![
                (DiffKind::Unchanged, "a"),
                (DiffKind::Removed, "b"),
                (DiffKind::Added, "x"),
                (DiffKind::Unchanged, "c"),
                (DiffKind::Added, "d"),
            ]
        );
    }
}
