use std::io::{BufRead, BufReader, Read, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use plura_core::settings::{
    AppSettings, CONFIG_DIRECTORY_VARIABLE, load_settings_from, save_settings_to,
};
use serde_json::{Value, json};

const RESPONSE_TIMEOUT: Duration = Duration::from_secs(30);
const EXIT_TIMEOUT: Duration = Duration::from_secs(10);
const PROTOCOL_VERSION: &str = "2025-11-25";
const EXPECTED_TOOLS: [&str; 20] = [
    "add_to_board",
    "connect_on_board",
    "create_board",
    "create_object",
    "get_board",
    "get_object",
    "import_arxiv",
    "link_objects",
    "list_boards",
    "list_objects",
    "list_spaces",
    "list_tags",
    "move_board_items",
    "remove_from_board",
    "restore_object",
    "search",
    "switch_space",
    "trash_object",
    "unlink_objects",
    "update_object",
];

struct McpSession {
    child: Child,
    stdin: Option<ChildStdin>,
    stdout_lines: Receiver<String>,
    stderr_collector: Option<JoinHandle<String>>,
    last_request_id: u64,
}

impl McpSession {
    fn start(vault: &Path) -> (Self, Value) {
        let config = vault.with_extension("config");
        Self::start_with(&config, Some(vault))
    }

    fn start_with(config: &Path, vault: Option<&Path>) -> (Self, Value) {
        let mut command = Command::new(env!("CARGO_BIN_EXE_plura-mcp"));
        command.env(CONFIG_DIRECTORY_VARIABLE, config);
        if let Some(vault) = vault {
            command.arg("--vault").arg(vault);
        }
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("plura-mcp starts");
        let stdin = child.stdin.take();
        let stdout = child.stdout.take().expect("stdout is piped");
        let stderr = child.stderr.take().expect("stderr is piped");
        let (line_sender, stdout_lines) = mpsc::channel();
        thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if line_sender.send(line).is_err() {
                    break;
                }
            }
        });
        let stderr_collector = thread::spawn(move || {
            let mut captured = String::new();
            let _ = BufReader::new(stderr).read_to_string(&mut captured);
            captured
        });
        let mut session = Self {
            child,
            stdin,
            stdout_lines,
            stderr_collector: Some(stderr_collector),
            last_request_id: 0,
        };
        let initialized = session.request(
            "initialize",
            json!({
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "plura-integration-test", "version": "0.0.0"}
            }),
        );
        session.send(&json!({"jsonrpc": "2.0", "method": "notifications/initialized"}));
        (session, initialized)
    }

    fn send(&mut self, message: &Value) {
        let stdin = self.stdin.as_mut().expect("stdin is open");
        let line = serde_json::to_string(message).expect("message serializes");
        writeln!(stdin, "{line}").expect("write to the server");
        stdin.flush().expect("flush");
    }

    fn receive(&self) -> Value {
        match self.stdout_lines.recv_timeout(RESPONSE_TIMEOUT) {
            Ok(line) => {
                let message: Value = serde_json::from_str(&line).unwrap_or_else(|error| {
                    panic!("stdout carried a non-JSON line {line:?}: {error}")
                });
                assert_eq!(message["jsonrpc"], "2.0", "not JSON-RPC: {line}");
                message
            }
            Err(RecvTimeoutError::Timeout) => panic!("no answer within {RESPONSE_TIMEOUT:?}"),
            Err(RecvTimeoutError::Disconnected) => panic!("the server closed stdout early"),
        }
    }

    fn request(&mut self, method: &str, params: Value) -> Value {
        self.last_request_id += 1;
        let id = self.last_request_id;
        self.send(&json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params}));
        loop {
            let message = self.receive();
            if message.get("id") == Some(&json!(id)) {
                return message;
            }
        }
    }

    fn call(&mut self, tool: &str, arguments: Value) -> (Value, bool) {
        let response = self.request("tools/call", json!({"name": tool, "arguments": arguments}));
        assert!(
            response.get("error").is_none(),
            "protocol error: {response}"
        );
        let content = response["result"]["content"]
            .as_array()
            .unwrap_or_else(|| panic!("no content in {response}"));
        assert_eq!(content.len(), 1, "one content item expected: {response}");
        assert_eq!(content[0]["type"], "text");
        let text = content[0]["text"].as_str().expect("text content");
        assert!(!text.contains('\n'), "answers must be compact JSON: {text}");
        let payload: Value = serde_json::from_str(text)
            .unwrap_or_else(|error| panic!("tool text is not JSON ({error}): {text}"));
        let is_error = response["result"]["isError"].as_bool().unwrap_or(false);
        (payload, is_error)
    }

    fn succeed(&mut self, tool: &str, arguments: Value) -> Value {
        let (payload, is_error) = self.call(tool, arguments);
        assert!(!is_error, "{tool} failed: {payload}");
        payload
    }

    fn fail(&mut self, tool: &str, arguments: Value) -> Value {
        let (payload, is_error) = self.call(tool, arguments);
        assert!(is_error, "{tool} should have failed: {payload}");
        payload["error"].clone()
    }

    fn finish(mut self) -> String {
        drop(self.stdin.take());
        let deadline = Instant::now() + EXIT_TIMEOUT;
        loop {
            if let Some(status) = self.child.try_wait().expect("poll exit") {
                assert!(status.success(), "server exited with {status}");
                break;
            }
            assert!(
                Instant::now() < deadline,
                "server kept running after stdin closed"
            );
            thread::sleep(Duration::from_millis(20));
        }
        self.stderr_collector
            .take()
            .expect("stderr collected once")
            .join()
            .expect("stderr collector")
    }
}

impl Drop for McpSession {
    fn drop(&mut self) {
        if matches!(self.child.try_wait(), Ok(None)) {
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
    }
}

#[test]
fn full_session_over_stdio() {
    let directory = tempfile::tempdir().expect("tempdir");
    let vault = directory.path().join("Vault");
    let (mut session, initialized) = McpSession::start(&vault);

    let info = &initialized["result"];
    assert_eq!(info["serverInfo"]["name"], "plura");
    assert_eq!(info["serverInfo"]["version"], env!("CARGO_PKG_VERSION"));
    assert_eq!(info["protocolVersion"], PROTOCOL_VERSION);
    assert!(info["capabilities"]["tools"].is_object());
    let instructions = info["instructions"].as_str().expect("instructions");
    for expected in [
        "paper",
        "concept",
        "idea",
        "direction",
        "Pipeline",
        "Hypothesis",
        "Do not write",
    ] {
        assert!(
            instructions.contains(expected),
            "instructions lack '{expected}'"
        );
    }

    let listed = session.request("tools/list", json!({}));
    let tools = listed["result"]["tools"].as_array().expect("tools");
    let mut names: Vec<&str> = tools
        .iter()
        .filter_map(|tool| tool["name"].as_str())
        .collect();
    names.sort_unstable();
    assert_eq!(names, EXPECTED_TOOLS);
    for tool in tools {
        assert!(
            tool["description"]
                .as_str()
                .is_some_and(|text| text.len() > 20),
            "{tool}"
        );
        assert_eq!(tool["inputSchema"]["type"], "object", "{tool}");
        let properties = tool["inputSchema"]["properties"]
            .as_object()
            .expect("properties");
        for (name, property) in properties {
            assert!(
                property["description"]
                    .as_str()
                    .is_some_and(|text| !text.is_empty()),
                "{}.{name} has no description",
                tool["name"]
            );
        }
    }
    let update = tools
        .iter()
        .find(|tool| tool["name"] == "update_object")
        .expect("update_object");
    assert_eq!(
        update["inputSchema"]["required"],
        json!(["id", "expected_revision"])
    );

    let seeded = session.succeed("list_objects", json!({"type": "direction"}));
    assert_eq!(seeded["total"], 7);
    assert_eq!(seeded["has_more"], false);
    let boards = session.succeed("list_boards", json!({}));
    assert_eq!(boards["total"], 2);

    let created = session.succeed(
        "create_object",
        json!({"objects": [
            {
                "type": "paper",
                "title": "Homogenization of creative writing",
                "fields": {"authors": ["Ada Lovelace"], "year": 2024, "directions": ["AI Homogenization"]},
                "tags": ["diversity"],
                "body": "Summary of the paper."
            },
            {"type": "concept", "title": "Output diversity"}
        ]}),
    );
    let paper = created["created"][0].clone();
    let concept = created["created"][1].clone();
    assert_eq!(
        paper["path"],
        "Papers/Homogenization of creative writing.md"
    );
    let paper_id = paper["id"].as_str().expect("id").to_owned();
    let first_revision = paper["revision"].as_str().expect("revision").to_owned();

    let read = session.succeed("get_object", json!({"id": paper_id}));
    assert_eq!(read["title"], "Homogenization of creative writing");
    assert_eq!(read["revision"], first_revision.as_str());
    assert_eq!(read["fields"]["year"], 2024);
    assert_eq!(read["fields"]["status"], "to_read");
    assert_eq!(read["body"], "Summary of the paper.\n");
    assert_eq!(read["backlinks"], json!([]));
    assert_eq!(read["boards"], json!([]));

    let updated = session.succeed(
        "update_object",
        json!({
            "id": paper_id,
            "expected_revision": first_revision,
            "fields": {"stance": "supports", "year": null, "venue": "CHI"},
            "tags": ["diversity", "writing"]
        }),
    );
    let second_revision = updated["revision"].as_str().expect("revision").to_owned();
    assert_ne!(second_revision, first_revision);
    assert_eq!(updated["fields"]["stance"], "supports");
    assert!(updated["fields"].get("year").is_none());

    let conflict = session.fail(
        "update_object",
        json!({"id": paper_id, "expected_revision": first_revision, "title": "Stale write"}),
    );
    assert_eq!(conflict["code"], "revision_conflict");
    assert_eq!(conflict["current_revision"], second_revision.as_str());
    let untouched = session.succeed("get_object", json!({"id": paper_id}));
    assert_eq!(untouched["title"], "Homogenization of creative writing");
    assert_eq!(untouched["revision"], second_revision.as_str());

    let missing = session.fail("get_object", json!({"id": "no-such-object"}));
    assert_eq!(missing["code"], "not_found");
    let invalid = session.fail(
        "update_object",
        json!({"id": paper_id, "expected_revision": second_revision, "fields": {"stance": "maybe"}}),
    );
    assert_eq!(invalid["code"], "invalid_argument");
    assert!(
        invalid["message"]
            .as_str()
            .expect("message")
            .contains("supports, contradicts, neutral, unknown")
    );

    let linked = session.succeed(
        "link_objects",
        json!({"source_id": paper_id, "target_id": concept["id"], "relation": "supports"}),
    );
    assert_eq!(linked["relations"][0]["type"], "supports");
    assert_eq!(
        linked["relations"][0]["target"]["title"],
        "Output diversity"
    );

    let added = session.succeed(
        "add_to_board",
        json!({"board": "Pipeline", "object_id": paper_id, "section": "diagnose"}),
    );
    assert_eq!(added["board"], "Boards/Pipeline.canvas");
    let item_id = added["item"]["id"].as_str().expect("item id").to_owned();
    let section_id = added["item"]["section"]
        .as_str()
        .expect("section")
        .to_owned();
    assert_eq!(added["item"]["kind"], "object");

    let note = session.succeed(
        "add_to_board",
        json!({"board": "Pipeline", "text": "Check the evaluation set", "section": "measure"}),
    );
    session.succeed(
        "connect_on_board",
        json!({"board": "Pipeline", "from": paper_id, "to": note["item"]["id"], "label": "evaluate"}),
    );

    let board = session.succeed("get_board", json!({"board": "Pipeline"}));
    assert_eq!(board["sections"].as_array().map(Vec::len), Some(5));
    assert_eq!(board["total_items"], 2);
    assert_eq!(board["total_edges"], 5);
    assert_eq!(board["has_more"], false);
    let items = board["items"].as_array().expect("items");
    let card = items
        .iter()
        .find(|item| item["id"] == item_id.as_str())
        .expect("card");
    assert_eq!(card["object"]["id"], paper_id.as_str());
    assert_eq!(card["section"], section_id.as_str());
    let diagnosis = board["sections"]
        .as_array()
        .expect("sections")
        .iter()
        .find(|section| section["id"] == section_id.as_str())
        .expect("section");
    assert_eq!(diagnosis["stage"], "diagnose");
    for (axis, extent) in [("x", "width"), ("y", "height")] {
        let start = card[axis].as_i64().expect("card position");
        let end = start + card[extent].as_i64().expect("card size");
        let section_start = diagnosis[axis].as_i64().expect("section position");
        let section_end = section_start + diagnosis[extent].as_i64().expect("section size");
        assert!(
            start >= section_start && end <= section_end,
            "card must sit inside its section"
        );
    }

    let found = session.succeed("search", json!({"query": "homogeniz", "types": ["paper"]}));
    assert_eq!(found["count"], 1);
    assert_eq!(found["results"][0]["id"], paper_id.as_str());
    let tags = session.succeed("list_tags", json!({}));
    assert_eq!(tags["total"], 2);

    let trashed = session.succeed("trash_object", json!({"id": concept["id"]}));
    assert_eq!(trashed["trashed"]["title"], "Output diversity");
    let restored = session.succeed("restore_object", json!({"id": concept["id"]}));
    assert_eq!(restored["restored"]["id"], concept["id"]);

    let on_disk =
        std::fs::read_to_string(vault.join("Papers/Homogenization of creative writing.md"))
            .expect("the paper is a plain file");
    assert!(on_disk.contains("venue: CHI"));
    assert!(vault.join("Boards/Pipeline.canvas").is_file());

    let stderr = session.finish();
    assert!(stderr.contains("plura-mcp: serving"), "{stderr}");
}

#[test]
fn malformed_calls_do_not_break_the_session() {
    let directory = tempfile::tempdir().expect("tempdir");
    let (mut session, _) = McpSession::start(&directory.path().join("Vault"));

    let unknown = session.request(
        "tools/call",
        json!({"name": "delete_everything", "arguments": {}}),
    );
    assert!(unknown.get("error").is_some(), "{unknown}");

    let empty_batch = session.fail("create_object", json!({"objects": []}));
    assert_eq!(empty_batch["code"], "invalid_argument");

    let partial = session.succeed(
        "create_object",
        json!({"objects": [
            {"type": "idea", "title": "Kept"},
            {"type": "idea", "title": "Broken", "fields": {"status": "finished"}},
            {"type": "idea", "title": "Never reached"}
        ]}),
    );
    assert_eq!(partial["created"].as_array().map(Vec::len), Some(1));
    assert_eq!(partial["failed_index"], 1);
    assert_eq!(partial["error"]["code"], "invalid_argument");

    let no_change = session.fail(
        "update_object",
        json!({"id": partial["created"][0]["id"], "expected_revision": partial["created"][0]["revision"]}),
    );
    assert_eq!(no_change["code"], "invalid_argument");

    let both = session.fail(
        "add_to_board",
        json!({"board": "Hypothesis", "object_id": partial["created"][0]["id"], "text": "and a note"}),
    );
    assert_eq!(both["code"], "invalid_argument");

    let ideas = session.succeed(
        "list_objects",
        json!({"type": "idea", "limit": 1, "offset": 1}),
    );
    assert_eq!(ideas["total"], 2);
    assert_eq!(ideas["items"].as_array().map(Vec::len), Some(1));
    assert_eq!(ideas["has_more"], false);
    session.finish();
}

fn show_in_app(config: &Path, folder: &Path) {
    let file = config.join("settings.json");
    let mut settings = load_settings_from(&file);
    settings.vault_path = Some(folder.to_path_buf());
    save_settings_to(&file, &settings).expect("save settings");
}

#[test]
fn every_answer_names_the_space_and_the_agent_can_switch() {
    let directory = tempfile::tempdir().expect("tempdir");
    let config = directory.path().join("config");
    let thesis = directory.path().join("Thesis folder");
    let side = directory.path().join("Side folder");
    for folder in [&config, &thesis, &side] {
        std::fs::create_dir_all(folder).expect("folder");
    }
    let mut settings = AppSettings::default();
    settings.register_space("Thesis", &thesis);
    settings.register_space("Side project", &side);
    settings.vault_path = Some(thesis.clone());
    save_settings_to(&config.join("settings.json"), &settings).expect("save settings");

    let (mut session, initialized) = McpSession::start_with(&config, None);
    let instructions = initialized["result"]["instructions"]
        .as_str()
        .expect("instructions");
    assert!(instructions.contains("switch_space"), "{instructions}");

    let listed = session.succeed("list_spaces", json!({}));
    assert_eq!(listed["space"], "Thesis");
    assert!(listed.get("notice").is_none(), "{listed}");
    let spaces = listed["spaces"].as_array().expect("spaces");
    assert_eq!(spaces.len(), 2);
    assert_eq!(spaces[0]["name"], "Thesis");
    assert_eq!(spaces[0]["current"], true);
    assert_eq!(spaces[0]["shown_in_app"], true);
    assert_eq!(spaces[1]["current"], false);
    assert_eq!(spaces[1]["available"], true);

    let created = session.succeed(
        "create_object",
        json!({"objects": [{"type": "idea", "title": "Written in thesis"}]}),
    );
    assert_eq!(created["space"], "Thesis");
    assert!(created.get("notice").is_none(), "{created}");
    let thesis_file = thesis.join(created["created"][0]["path"].as_str().expect("path"));
    assert!(thesis_file.is_file());

    show_in_app(&config, &side);
    let warned = session.succeed("list_objects", json!({"type": "idea"}));
    assert_eq!(warned["space"], "Thesis");
    assert_eq!(warned["total"], 1);
    let notice = warned["notice"].as_str().expect("notice");
    assert!(notice.contains("'Side project'"), "{notice}");
    assert!(notice.contains("'Thesis'"), "{notice}");
    assert!(notice.contains("switch_space"), "{notice}");

    let missing = session.fail("get_object", json!({"id": "no-such-object"}));
    assert_eq!(missing["code"], "not_found");
    let (failed, _) = session.call("get_object", json!({"id": "no-such-object"}));
    assert_eq!(failed["space"], "Thesis");
    assert!(failed["notice"].is_string(), "{failed}");

    let unknown = session.fail("switch_space", json!({"space": "Nowhere"}));
    assert_eq!(unknown["code"], "not_found");
    let message = unknown["message"].as_str().expect("message");
    assert!(message.contains("Thesis, Side project"), "{message}");

    let switched = session.succeed("switch_space", json!({"space": "side PROJECT"}));
    assert_eq!(switched["switched"], true);
    assert_eq!(switched["space"], "Side project");
    assert!(switched.get("notice").is_none(), "{switched}");

    let empty = session.succeed("list_objects", json!({"type": "idea"}));
    assert_eq!(empty["space"], "Side project");
    assert_eq!(empty["total"], 0);
    let other = session.succeed(
        "create_object",
        json!({"objects": [{"type": "idea", "title": "Written in side"}]}),
    );
    let side_file = side.join(other["created"][0]["path"].as_str().expect("path"));
    assert!(side_file.is_file());
    assert!(!thesis.join("Ideas").join("Written in side.md").exists());

    let after = session.succeed("list_spaces", json!({}));
    assert_eq!(after["spaces"][1]["current"], true);
    assert_eq!(after["spaces"][0]["current"], false);

    let back = session.succeed(
        "switch_space",
        json!({"space": thesis.display().to_string()}),
    );
    assert_eq!(back["space"], "Thesis");
    assert!(back["notice"].is_string(), "{back}");
    session.finish();
}

#[test]
fn without_a_space_the_server_explains_and_exits() {
    let directory = tempfile::tempdir().expect("tempdir");
    let output = Command::new(env!("CARGO_BIN_EXE_plura-mcp"))
        .env(CONFIG_DIRECTORY_VARIABLE, directory.path())
        .stdin(Stdio::null())
        .output()
        .expect("run");
    assert_eq!(output.status.code(), Some(1));
    assert!(output.stdout.is_empty());
    let message = String::from_utf8_lossy(&output.stderr);
    assert!(message.contains("no space is open yet"), "{message}");
}

#[test]
fn version_flag_prints_and_exits() {
    let output = Command::new(env!("CARGO_BIN_EXE_plura-mcp"))
        .arg("--version")
        .output()
        .expect("run");
    assert!(output.status.success());
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        format!("plura-mcp {}", env!("CARGO_PKG_VERSION"))
    );
    let rejected = Command::new(env!("CARGO_BIN_EXE_plura-mcp"))
        .arg("--nonsense")
        .output()
        .expect("run");
    assert_eq!(rejected.status.code(), Some(2));
    assert!(rejected.stdout.is_empty());
}
