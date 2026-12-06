use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use directories::BaseDirs;
use serde::Serialize;
use serde_json::{Map, Value, json};
use toml_edit::{Array, DocumentMut, Item, Table, value};

use crate::error::{PluraError, PluraResult};
use crate::vault::write_atomic;

pub const SERVER_KEY: &str = "plura";
const TOML_SERVERS_KEY: &str = "mcp_servers";
const CONTEXT_LINES: usize = 3;
const LARGEST_COMPARED_AREA: usize = 4_000_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AgentClient {
    ClaudeDesktop,
    ClaudeCode,
    Codex,
    GeminiCli,
    Cursor,
    VisualStudioCode,
    Windsurf,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ConfigFormat {
    Json {
        servers_key: &'static str,
        declares_transport: bool,
    },
    Toml,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ServerEntry {
    pub command: String,
    pub args: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ConnectionState {
    ClientNotFound,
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
    Skipped,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct DiffLine {
    pub kind: DiffKind,
    pub text: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConnectionPlan {
    pub client: AgentClient,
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

impl AgentClient {
    pub const ALL: [AgentClient; 7] = [
        AgentClient::ClaudeDesktop,
        AgentClient::ClaudeCode,
        AgentClient::Codex,
        AgentClient::GeminiCli,
        AgentClient::Cursor,
        AgentClient::VisualStudioCode,
        AgentClient::Windsurf,
    ];

    pub fn name(self) -> &'static str {
        match self {
            AgentClient::ClaudeDesktop => "Claude Desktop",
            AgentClient::ClaudeCode => "Claude Code",
            AgentClient::Codex => "Codex",
            AgentClient::GeminiCli => "Gemini CLI",
            AgentClient::Cursor => "Cursor",
            AgentClient::VisualStudioCode => "Visual Studio Code",
            AgentClient::Windsurf => "Windsurf",
        }
    }

    fn format(self) -> ConfigFormat {
        match self {
            AgentClient::Codex => ConfigFormat::Toml,
            AgentClient::VisualStudioCode => ConfigFormat::Json {
                servers_key: "servers",
                declares_transport: true,
            },
            AgentClient::ClaudeCode => ConfigFormat::Json {
                servers_key: "mcpServers",
                declares_transport: true,
            },
            AgentClient::ClaudeDesktop
            | AgentClient::GeminiCli
            | AgentClient::Cursor
            | AgentClient::Windsurf => ConfigFormat::Json {
                servers_key: "mcpServers",
                declares_transport: false,
            },
        }
    }

    pub fn config_path(self) -> Option<PathBuf> {
        let directories = BaseDirs::new()?;
        let home = directories.home_dir();
        let settings = directories.config_dir();
        Some(match self {
            AgentClient::ClaudeDesktop => {
                settings.join("Claude").join("claude_desktop_config.json")
            }
            AgentClient::ClaudeCode => home.join(".claude.json"),
            AgentClient::Codex => home.join(".codex").join("config.toml"),
            AgentClient::GeminiCli => home.join(".gemini").join("settings.json"),
            AgentClient::Cursor => home.join(".cursor").join("mcp.json"),
            AgentClient::VisualStudioCode => settings.join("Code").join("User").join("mcp.json"),
            AgentClient::Windsurf => home
                .join(".codeium")
                .join("windsurf")
                .join("mcp_config.json"),
        })
    }

    fn is_present(self, config_path: &Path) -> bool {
        match self {
            AgentClient::ClaudeCode => {
                config_path.is_file() || config_path.with_file_name(".claude").is_dir()
            }
            _ => config_path.parent().is_some_and(Path::is_dir),
        }
    }
}

pub fn server_entry(helper: &Path) -> ServerEntry {
    ServerEntry {
        command: helper.display().to_string(),
        args: Vec::new(),
    }
}

pub fn pinned_server_entry(helper: &Path, vault: &Path) -> ServerEntry {
    ServerEntry {
        command: helper.display().to_string(),
        args: vec!["--vault".to_owned(), vault.display().to_string()],
    }
}

fn json_entry(entry: &ServerEntry, declares_transport: bool) -> Value {
    if declares_transport {
        json!({ "type": "stdio", "command": entry.command, "args": entry.args })
    } else {
        json!(entry)
    }
}

fn json_entry_matches(found: &Value, entry: &ServerEntry) -> bool {
    found.get("command") == Some(&json!(entry.command))
        && found.get("args") == Some(&json!(entry.args))
}

fn toml_entry_matches(found: &Item, entry: &ServerEntry) -> bool {
    let command = found.get("command").and_then(Item::as_str);
    let args: Option<Vec<&str>> = found
        .get("args")
        .and_then(Item::as_array)
        .map(|args| args.iter().filter_map(toml_edit::Value::as_str).collect());
    command == Some(entry.command.as_str())
        && args.is_some_and(|args| {
            args.iter()
                .copied()
                .eq(entry.args.iter().map(String::as_str))
        })
}

fn indentation_of(text: &str) -> String {
    text.lines()
        .find_map(|line| {
            let indent: String = line
                .chars()
                .take_while(|character| *character == ' ' || *character == '\t')
                .collect();
            (!indent.is_empty() && indent.len() < line.len()).then_some(indent)
        })
        .unwrap_or_else(|| "  ".to_owned())
}

fn render_json(value: &Value, indentation: &str) -> String {
    let mut buffer = Vec::new();
    let formatter = serde_json::ser::PrettyFormatter::with_indent(indentation.as_bytes());
    let mut serializer = serde_json::Serializer::with_formatter(&mut buffer, formatter);
    if value.serialize(&mut serializer).is_err() {
        return "{}\n".to_owned();
    }
    let mut text = String::from_utf8(buffer).unwrap_or_else(|_| "{}".to_owned());
    text.push('\n');
    text
}

pub fn configuration_snippet(client: AgentClient, entry: &ServerEntry) -> String {
    match client.format() {
        ConfigFormat::Json {
            servers_key,
            declares_transport,
        } => render_json(
            &json!({ servers_key: { SERVER_KEY: json_entry(entry, declares_transport) } }),
            "  ",
        ),
        ConfigFormat::Toml => {
            let mut document = DocumentMut::new();
            write_toml_entry(&mut document, entry);
            document.to_string()
        }
    }
}

fn read_config(config_path: &Path) -> PluraResult<Option<String>> {
    match fs::read_to_string(config_path) {
        Ok(text) => Ok(Some(text)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

fn parse_json(client: AgentClient, text: &str) -> PluraResult<Map<String, Value>> {
    if text.trim().is_empty() {
        return Ok(Map::new());
    }
    match serde_json::from_str::<Value>(text) {
        Ok(Value::Object(root)) => Ok(root),
        Ok(_) => Err(PluraError::Parse(format!(
            "the {} configuration is not a JSON object",
            client.name()
        ))),
        Err(error) => Err(PluraError::Parse(format!(
            "the {} configuration is not plain JSON, so Plura will not rewrite it: {error}",
            client.name()
        ))),
    }
}

fn parse_toml(client: AgentClient, text: &str) -> PluraResult<DocumentMut> {
    text.parse::<DocumentMut>().map_err(|error| {
        PluraError::Parse(format!(
            "the {} configuration is not valid TOML: {error}",
            client.name()
        ))
    })
}

fn write_toml_entry(document: &mut DocumentMut, entry: &ServerEntry) {
    if !document.contains_key(TOML_SERVERS_KEY) {
        let mut servers = Table::new();
        servers.set_implicit(true);
        document[TOML_SERVERS_KEY] = Item::Table(servers);
    }
    let servers = &mut document[TOML_SERVERS_KEY];
    if servers.get(SERVER_KEY).is_none() {
        servers[SERVER_KEY] = Item::Table(Table::new());
    }
    let mut args = Array::new();
    for argument in &entry.args {
        args.push(argument.as_str());
    }
    servers[SERVER_KEY]["command"] = value(entry.command.as_str());
    servers[SERVER_KEY]["args"] = value(args);
}

fn existing_state(client: AgentClient, text: &str, entry: &ServerEntry) -> Option<ConnectionState> {
    match client.format() {
        ConfigFormat::Json { servers_key, .. } => {
            let root = parse_json(client, text).ok()?;
            Some(
                match root
                    .get(servers_key)
                    .and_then(|servers| servers.get(SERVER_KEY))
                {
                    None => ConnectionState::NotConnected,
                    Some(found) if json_entry_matches(found, entry) => ConnectionState::Connected,
                    Some(_) => ConnectionState::ConnectedDifferently,
                },
            )
        }
        ConfigFormat::Toml => {
            let document = parse_toml(client, text).ok()?;
            let found = document
                .get(TOML_SERVERS_KEY)
                .and_then(|servers| servers.get(SERVER_KEY));
            Some(match found {
                None => ConnectionState::NotConnected,
                Some(found) if toml_entry_matches(found, entry) => ConnectionState::Connected,
                Some(_) => ConnectionState::ConnectedDifferently,
            })
        }
    }
}

pub fn connection_state(
    client: AgentClient,
    config_path: &Path,
    entry: &ServerEntry,
) -> ConnectionState {
    let existing = read_config(config_path).ok().flatten();
    match existing.and_then(|text| existing_state(client, &text, entry)) {
        Some(state) => state,
        None if client.is_present(config_path) => ConnectionState::NotConnected,
        None => ConnectionState::ClientNotFound,
    }
}

fn planned_json(
    client: AgentClient,
    before: &str,
    entry: &ServerEntry,
    servers_key: &str,
    declares_transport: bool,
) -> PluraResult<String> {
    let mut root = parse_json(client, before)?;
    let servers = root
        .entry(servers_key.to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Value::Object(servers) = servers else {
        return Err(PluraError::Parse(format!(
            "'{servers_key}' in the {} configuration is not a JSON object",
            client.name()
        )));
    };
    if servers
        .get(SERVER_KEY)
        .is_some_and(|found| json_entry_matches(found, entry))
    {
        return Ok(before.to_owned());
    }
    servers.insert(SERVER_KEY.to_owned(), json_entry(entry, declares_transport));
    Ok(render_json(&Value::Object(root), &indentation_of(before)))
}

fn planned_toml(client: AgentClient, before: &str, entry: &ServerEntry) -> PluraResult<String> {
    let mut document = parse_toml(client, before)?;
    let already_connected = document
        .get(TOML_SERVERS_KEY)
        .and_then(|servers| servers.get(SERVER_KEY))
        .is_some_and(|found| toml_entry_matches(found, entry));
    if already_connected {
        return Ok(before.to_owned());
    }
    if document
        .get(TOML_SERVERS_KEY)
        .is_some_and(|servers| !servers.is_table_like())
    {
        return Err(PluraError::Parse(format!(
            "'{TOML_SERVERS_KEY}' in the {} configuration is not a table",
            client.name()
        )));
    }
    write_toml_entry(&mut document, entry);
    Ok(document.to_string())
}

pub fn plan_connection(
    client: AgentClient,
    config_path: &Path,
    entry: &ServerEntry,
) -> PluraResult<ConnectionPlan> {
    let existing = read_config(config_path)?;
    let before = existing.clone().unwrap_or_default();
    let after = match client.format() {
        ConfigFormat::Json {
            servers_key,
            declares_transport,
        } => planned_json(client, &before, entry, servers_key, declares_transport)?,
        ConfigFormat::Toml => planned_toml(client, &before, entry)?,
    };
    Ok(ConnectionPlan {
        client,
        config_path: config_path.to_path_buf(),
        config_existed: existing.is_some(),
        diff: changed_hunks(&before, &after),
        before,
        after,
    })
}

pub fn apply_connection(plan: &ConnectionPlan, backup_label: &str) -> PluraResult<Option<PathBuf>> {
    let current = read_config(&plan.config_path)?;
    if current.clone().unwrap_or_default() != plan.before
        || current.is_some() != plan.config_existed
    {
        return Err(PluraError::invalid(format!(
            "the {} configuration changed since it was reviewed, review it again",
            plan.client.name()
        )));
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
    let stem = config_path
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_else(|| "config".to_owned());
    let extension = config_path
        .extension()
        .map(|extension| format!(".{}", extension.to_string_lossy()))
        .unwrap_or_default();
    config_path.with_file_name(format!("{stem}.backup-{safe_label}{extension}"))
}

fn line(kind: DiffKind, text: &str) -> DiffLine {
    DiffLine {
        kind,
        text: text.to_owned(),
    }
}

fn middle_diff(old: &[&str], new: &[&str]) -> Vec<DiffLine> {
    if old.len().saturating_mul(new.len()) > LARGEST_COMPARED_AREA {
        return old
            .iter()
            .map(|text| line(DiffKind::Removed, text))
            .chain(new.iter().map(|text| line(DiffKind::Added, text)))
            .collect();
    }
    let mut common = vec![vec![0u32; new.len() + 1]; old.len() + 1];
    for (old_index, old_line) in old.iter().enumerate().rev() {
        for (new_index, new_line) in new.iter().enumerate().rev() {
            common[old_index][new_index] = if old_line == new_line {
                common[old_index + 1][new_index + 1] + 1
            } else {
                common[old_index + 1][new_index].max(common[old_index][new_index + 1])
            };
        }
    }
    let mut diff = Vec::with_capacity(old.len() + new.len());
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

pub fn line_diff(before: &str, after: &str) -> Vec<DiffLine> {
    let old: Vec<&str> = before.lines().collect();
    let new: Vec<&str> = after.lines().collect();
    let shared_start = old
        .iter()
        .zip(new.iter())
        .take_while(|(old_line, new_line)| old_line == new_line)
        .count();
    let shared_end = old[shared_start..]
        .iter()
        .rev()
        .zip(new[shared_start..].iter().rev())
        .take_while(|(old_line, new_line)| old_line == new_line)
        .count();
    let mut diff: Vec<DiffLine> = old[..shared_start]
        .iter()
        .map(|text| line(DiffKind::Unchanged, text))
        .collect();
    diff.extend(middle_diff(
        &old[shared_start..old.len() - shared_end],
        &new[shared_start..new.len() - shared_end],
    ));
    diff.extend(
        old[old.len() - shared_end..]
            .iter()
            .map(|text| line(DiffKind::Unchanged, text)),
    );
    diff
}

pub fn changed_hunks(before: &str, after: &str) -> Vec<DiffLine> {
    let full = line_diff(before, after);
    let mut keep = vec![false; full.len()];
    for (index, entry) in full.iter().enumerate() {
        if entry.kind != DiffKind::Unchanged {
            let start = index.saturating_sub(CONTEXT_LINES);
            let end = (index + CONTEXT_LINES + 1).min(full.len());
            keep[start..end].fill(true);
        }
    }
    let mut hunks = Vec::new();
    let mut skipping = false;
    for (entry, kept) in full.into_iter().zip(keep) {
        if kept {
            hunks.push(entry);
            skipping = false;
        } else if !skipping {
            hunks.push(line(DiffKind::Skipped, ""));
            skipping = true;
        }
    }
    hunks
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXISTING_JSON: &str = "{\n  \"mcpServers\": {\n    \"other\": {\n      \"command\": \"/bin/other\",\n      \"args\": [\n        \"--flag\"\n      ]\n    }\n  },\n  \"preferences\": {\n    \"theme\": \"dark\"\n  }\n}\n";
    const EXISTING_TOML: &str = "# my settings\nmodel = \"gpt\"\n\n[mcp_servers.other]\ncommand = \"/bin/other\" # keep me\nargs = [\"--flag\"]\n";

    fn entry() -> ServerEntry {
        pinned_server_entry(
            Path::new("/Applications/Plura.app/Contents/Helpers/plura-mcp"),
            Path::new("/Users/someone/Documents/Plura"),
        )
    }

    fn config_file(directory: &Path, name: &str) -> PathBuf {
        let folder = directory.join("client");
        fs::create_dir_all(&folder).expect("mkdir");
        folder.join(name)
    }

    #[test]
    fn connecting_adds_only_the_plura_entry() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_file(directory.path(), "claude_desktop_config.json");
        let client = AgentClient::ClaudeDesktop;
        fs::write(&config, EXISTING_JSON).expect("write");
        assert_eq!(
            connection_state(client, &config, &entry()),
            ConnectionState::NotConnected
        );

        let plan = plan_connection(client, &config, &entry()).expect("plan");
        assert!(plan.changes_anything());
        assert!(plan.diff.iter().all(|line| line.kind != DiffKind::Removed));
        let added: Vec<&str> = plan
            .diff
            .iter()
            .filter(|line| line.kind == DiffKind::Added)
            .map(|line| line.text.trim())
            .collect();
        assert!(added.contains(&"\"plura\": {"));
        assert!(added.contains(&"\"--vault\","));
        assert_eq!(fs::read_to_string(&config).expect("read"), EXISTING_JSON);

        let backup = apply_connection(&plan, "2026-12-06T10:00:00Z")
            .expect("apply")
            .expect("backup is made");
        assert_eq!(
            backup.file_name().and_then(|name| name.to_str()),
            Some("claude_desktop_config.backup-2026-12-06T10-00-00Z.json")
        );
        assert_eq!(fs::read_to_string(&backup).expect("backup"), EXISTING_JSON);
        let written: Value =
            serde_json::from_str(&fs::read_to_string(&config).expect("read")).expect("json");
        assert_eq!(written["mcpServers"]["other"]["command"], "/bin/other");
        assert_eq!(written["preferences"]["theme"], "dark");
        assert_eq!(written["mcpServers"]["plura"], json!(entry()));
        assert_eq!(
            connection_state(client, &config, &entry()),
            ConnectionState::Connected
        );
    }

    #[test]
    fn every_json_client_gets_its_own_shape() {
        let directory = tempfile::tempdir().expect("tempdir");
        let expectations = [
            (AgentClient::ClaudeCode, "mcpServers", true),
            (AgentClient::GeminiCli, "mcpServers", false),
            (AgentClient::Cursor, "mcpServers", false),
            (AgentClient::VisualStudioCode, "servers", true),
            (AgentClient::Windsurf, "mcpServers", false),
        ];
        for (client, servers_key, declares_transport) in expectations {
            let config = config_file(directory.path(), &format!("{}.json", client.name()));
            let plan = plan_connection(client, &config, &entry()).expect("plan");
            assert_eq!(apply_connection(&plan, "label").expect("apply"), None);
            let written: Value =
                serde_json::from_str(&fs::read_to_string(&config).expect("read")).expect("json");
            let server = &written[servers_key][SERVER_KEY];
            assert_eq!(
                server["command"],
                entry().command.as_str(),
                "{}",
                client.name()
            );
            assert_eq!(server["args"], json!(entry().args));
            assert_eq!(server.get("type").is_some(), declares_transport);
            assert_eq!(
                connection_state(client, &config, &entry()),
                ConnectionState::Connected
            );
            assert_eq!(
                fs::read_to_string(&config).expect("read"),
                configuration_snippet(client, &entry())
            );
        }
    }

    #[test]
    fn codex_configuration_keeps_comments_and_other_servers() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_file(directory.path(), "config.toml");
        let client = AgentClient::Codex;
        fs::write(&config, EXISTING_TOML).expect("write");
        assert_eq!(
            connection_state(client, &config, &entry()),
            ConnectionState::NotConnected
        );
        let plan = plan_connection(client, &config, &entry()).expect("plan");
        assert!(plan.diff.iter().all(|line| line.kind != DiffKind::Removed));
        let backup = apply_connection(&plan, "label").expect("apply");
        assert_eq!(
            backup.and_then(|path| path
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())),
            Some("config.backup-label.toml".to_owned())
        );
        let written = fs::read_to_string(&config).expect("read");
        assert!(written.starts_with(EXISTING_TOML));
        assert!(written.contains("[mcp_servers.plura]"));
        assert!(written.contains("args = [\"--vault\", \"/Users/someone/Documents/Plura\"]"));
        assert_eq!(
            connection_state(client, &config, &entry()),
            ConnectionState::Connected
        );
        assert!(
            !plan_connection(client, &config, &entry())
                .expect("plan")
                .changes_anything()
        );

        let moved = pinned_server_entry(Path::new("/new/plura-mcp"), Path::new("/new/vault"));
        assert_eq!(
            connection_state(client, &config, &moved),
            ConnectionState::ConnectedDifferently
        );
        let update = plan_connection(client, &config, &moved).expect("plan");
        apply_connection(&update, "again").expect("apply");
        let rewritten = fs::read_to_string(&config).expect("read");
        assert_eq!(rewritten.matches("[mcp_servers.plura]").count(), 1);
        assert!(rewritten.contains("command = \"/new/plura-mcp\""));
        assert!(rewritten.contains("# keep me"));
    }

    #[test]
    fn an_entry_pinned_to_one_space_is_replaced_by_a_free_one() {
        let directory = tempfile::tempdir().expect("tempdir");
        let helper = Path::new("/Applications/Plura.app/Contents/Helpers/plura-mcp");
        let free = server_entry(helper);
        assert!(free.args.is_empty());
        for (client, name) in [
            (AgentClient::Cursor, "mcp.json"),
            (AgentClient::Codex, "config.toml"),
        ] {
            let config = config_file(directory.path(), name);
            let pinned = plan_connection(client, &config, &entry()).expect("plan");
            apply_connection(&pinned, "pinned").expect("apply");
            assert_eq!(
                connection_state(client, &config, &free),
                ConnectionState::ConnectedDifferently
            );
            let update = plan_connection(client, &config, &free).expect("plan");
            apply_connection(&update, "free").expect("apply");
            let written = fs::read_to_string(&config).expect("read");
            assert!(!written.contains("--vault"), "{written}");
            assert_eq!(
                connection_state(client, &config, &free),
                ConnectionState::Connected
            );
        }
    }

    #[test]
    fn codex_snippet_is_a_ready_table() {
        let snippet = configuration_snippet(AgentClient::Codex, &entry());
        assert!(snippet.starts_with("[mcp_servers.plura]\ncommand = "));
        assert!(snippet.parse::<DocumentMut>().is_ok());
    }

    #[test]
    fn indentation_of_the_existing_file_is_kept() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_file(directory.path(), "mcp.json");
        fs::write(&config, "{\n\t\"servers\": {}\n}\n").expect("write");
        let plan = plan_connection(AgentClient::VisualStudioCode, &config, &entry()).expect("plan");
        assert!(
            plan.after
                .contains("\n\t\t\"plura\": {\n\t\t\t\"type\": \"stdio\",")
        );
    }

    #[test]
    fn connecting_twice_changes_nothing() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_file(directory.path(), "mcp.json");
        let client = AgentClient::Cursor;
        fs::write(&config, EXISTING_JSON).expect("write");
        apply_connection(
            &plan_connection(client, &config, &entry()).expect("plan"),
            "one",
        )
        .expect("apply");
        let second = plan_connection(client, &config, &entry()).expect("plan again");
        assert!(!second.changes_anything());
        assert!(
            second
                .diff
                .iter()
                .all(|line| line.kind == DiffKind::Skipped)
        );
        assert_eq!(apply_connection(&second, "two").expect("apply"), None);
        assert!(!config.with_file_name("mcp.backup-two.json").exists());
    }

    #[test]
    fn stale_plan_is_refused() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = config_file(directory.path(), "settings.json");
        fs::write(&config, EXISTING_JSON).expect("write");
        let plan = plan_connection(AgentClient::GeminiCli, &config, &entry()).expect("plan");
        fs::write(&config, "{}\n").expect("someone else writes");
        let error = apply_connection(&plan, "label").expect_err("stale");
        assert_eq!(error.code(), "invalid_argument");
        assert_eq!(fs::read_to_string(&config).expect("read"), "{}\n");
    }

    #[test]
    fn unreadable_configurations_are_never_overwritten() {
        let directory = tempfile::tempdir().expect("tempdir");
        let json = config_file(directory.path(), "mcp.json");
        for broken in [
            "{ not json",
            "[1, 2]",
            "{\"servers\": []}",
            "{\n  // a comment\n  \"servers\": {}\n}",
        ] {
            fs::write(&json, broken).expect("write");
            assert!(matches!(
                plan_connection(AgentClient::VisualStudioCode, &json, &entry()),
                Err(PluraError::Parse(_))
            ));
            assert_eq!(fs::read_to_string(&json).expect("read"), broken);
        }
        let toml = config_file(directory.path(), "config.toml");
        for broken in ["mcp_servers = 3\n", "[mcp_servers\n"] {
            fs::write(&toml, broken).expect("write");
            assert!(matches!(
                plan_connection(AgentClient::Codex, &toml, &entry()),
                Err(PluraError::Parse(_))
            ));
            assert_eq!(fs::read_to_string(&toml).expect("read"), broken);
        }
    }

    #[test]
    fn a_missing_folder_means_the_client_is_not_installed() {
        let directory = tempfile::tempdir().expect("tempdir");
        let config = directory.path().join("Cursor").join("mcp.json");
        assert_eq!(
            connection_state(AgentClient::Cursor, &config, &entry()),
            ConnectionState::ClientNotFound
        );
        fs::create_dir_all(config.parent().expect("parent")).expect("mkdir");
        assert_eq!(
            connection_state(AgentClient::Cursor, &config, &entry()),
            ConnectionState::NotConnected
        );
        let claude_code = directory.path().join("home").join(".claude.json");
        fs::create_dir_all(claude_code.parent().expect("parent")).expect("mkdir");
        assert_eq!(
            connection_state(AgentClient::ClaudeCode, &claude_code, &entry()),
            ConnectionState::ClientNotFound
        );
        fs::create_dir_all(claude_code.with_file_name(".claude")).expect("mkdir");
        assert_eq!(
            connection_state(AgentClient::ClaudeCode, &claude_code, &entry()),
            ConnectionState::NotConnected
        );
    }

    #[test]
    fn default_paths_follow_each_client() {
        let endings = [
            (
                AgentClient::ClaudeDesktop,
                "Claude/claude_desktop_config.json",
            ),
            (AgentClient::ClaudeCode, ".claude.json"),
            (AgentClient::Codex, ".codex/config.toml"),
            (AgentClient::GeminiCli, ".gemini/settings.json"),
            (AgentClient::Cursor, ".cursor/mcp.json"),
            (AgentClient::VisualStudioCode, "Code/User/mcp.json"),
            (AgentClient::Windsurf, ".codeium/windsurf/mcp_config.json"),
        ];
        assert_eq!(endings.len(), AgentClient::ALL.len());
        for (client, ending) in endings {
            let path = client.config_path().expect("config path");
            assert!(path.ends_with(ending), "{}", client.name());
        }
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

    #[test]
    fn a_small_change_in_a_huge_file_is_shown_as_one_short_hunk() {
        let mut before = String::new();
        for number in 0..60_000 {
            before.push_str(&format!("line {number}\n"));
        }
        let after = before.replace("line 30000\n", "line 30000\ninserted\n");
        let started = std::time::Instant::now();
        let hunks = changed_hunks(&before, &after);
        assert!(started.elapsed() < std::time::Duration::from_secs(2));
        let kinds: Vec<DiffKind> = hunks.iter().map(|line| line.kind).collect();
        assert_eq!(kinds.first(), Some(&DiffKind::Skipped));
        assert_eq!(kinds.last(), Some(&DiffKind::Skipped));
        assert_eq!(
            kinds
                .iter()
                .filter(|kind| **kind == DiffKind::Added)
                .count(),
            1
        );
        assert_eq!(hunks.len(), 2 + 1 + CONTEXT_LINES * 2);
    }
}
