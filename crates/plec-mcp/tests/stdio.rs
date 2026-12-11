use std::io::{BufRead, BufReader, Read, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use plec_core::settings::{
    AppSettings, CONFIG_DIRECTORY_VARIABLE, load_settings_from, save_settings_to,
};
use serde_json::{Value, json};

const RESPONSE_TIMEOUT: Duration = Duration::from_secs(30);
const EXIT_TIMEOUT: Duration = Duration::from_secs(10);
const CLIENT_NAME: &str = "plec-integration-test";
const PROTOCOL_VERSION: &str = "2025-11-25";
const EXPECTED_TOOLS: [&str; 24] = [
    "add_to_board",
    "connect_on_board",
    "create_board",
    "create_object",
    "describe_space",
    "export_bibtex",
    "get_board",
    "get_object",
    "import_arxiv",
    "import_bibtex",
    "import_doi",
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
        let mut command = Command::new(env!("CARGO_BIN_EXE_plec-mcp"));
        command.env(CONFIG_DIRECTORY_VARIABLE, config);
        if let Some(vault) = vault {
            command.arg("--vault").arg(vault);
        }
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("plec-mcp starts");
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
                "clientInfo": {"name": CLIENT_NAME, "version": "0.0.0"}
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

    fn wait_for_notification(&self, method: &str) {
        let deadline = Instant::now() + RESPONSE_TIMEOUT;
        while Instant::now() < deadline {
            let message = self.receive();
            if message["method"] == method {
                return;
            }
        }
        panic!("no {method} notification arrived");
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
    assert_eq!(info["serverInfo"]["name"], "plec");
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
    let import = tools
        .iter()
        .find(|tool| tool["name"] == "import_arxiv")
        .expect("import_arxiv");
    assert_eq!(import["inputSchema"]["required"], json!(["reference"]));
    assert_eq!(
        import["inputSchema"]["properties"]["download_pdf"]["type"],
        "boolean"
    );
    assert_eq!(
        import["inputSchema"]["properties"]["download_pdf"]["default"],
        false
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
    assert!(stderr.contains("plec-mcp: serving"), "{stderr}");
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
fn prompts_are_listed_and_filled_with_arguments() {
    let directory = tempfile::tempdir().expect("tempdir");
    let (mut session, initialized) = McpSession::start(&directory.path().join("Vault"));
    assert!(initialized["result"]["capabilities"]["prompts"].is_object());

    let listed = session.request("prompts/list", json!({}));
    let prompts = listed["result"]["prompts"].as_array().expect("prompts");
    let mut names: Vec<&str> = prompts
        .iter()
        .filter_map(|prompt| prompt["name"].as_str())
        .collect();
    names.sort_unstable();
    assert_eq!(
        names,
        vec![
            "arrange_pipeline",
            "challenge_hypothesis",
            "fill_paper_fields",
            "find_connections",
            "import_reading_list",
            "literature_table",
            "triage_inbox",
            "weekly_review",
        ]
    );
    for prompt in prompts {
        assert!(
            prompt["description"]
                .as_str()
                .is_some_and(|text| !text.is_empty()),
            "{prompt}"
        );
    }
    let table = prompts
        .iter()
        .find(|prompt| prompt["name"] == "literature_table")
        .expect("literature_table");
    assert_eq!(table["arguments"][0]["name"], "direction");
    assert_eq!(table["arguments"][0]["required"], true);

    let filled = session.request(
        "prompts/get",
        json!({"name": "literature_table", "arguments": {"direction": "Mode Collapse"}}),
    );
    let messages = filled["result"]["messages"].as_array().expect("messages");
    assert_eq!(messages.len(), 1);
    assert_eq!(messages[0]["role"], "user");
    let text = messages[0]["content"]["text"].as_str().expect("text");
    assert!(text.contains("Direction: Mode Collapse"), "{text}");
    assert!(text.contains("Change nothing"), "{text}");
    assert!(!text.contains('\u{2014}'));

    let plain = session.request("prompts/get", json!({"name": "weekly_review"}));
    assert!(
        plain["result"]["messages"][0]["content"]["text"].is_string(),
        "{plain}"
    );

    let missing = session.request("prompts/get", json!({"name": "literature_table"}));
    assert!(missing.get("error").is_some(), "{missing}");
    session.finish();
}

#[test]
fn changes_made_through_the_server_are_journaled_under_the_client_name() {
    let directory = tempfile::tempdir().expect("tempdir");
    let vault = directory.path().join("Vault");
    let (mut session, _) = McpSession::start(&vault);
    let created = session.succeed(
        "create_object",
        json!({"objects": [{"type": "idea", "title": "Journaled idea"}]}),
    );
    session.succeed("list_objects", json!({"type": "idea"}));
    session.succeed("trash_object", json!({"id": created["created"][0]["id"]}));
    session.finish();

    let workspace =
        plec_core::Workspace::open_with_starter_data(&vault, plec_core::Language::English, false)
            .expect("open");
    let entries = workspace.list_activity(10).expect("activity");
    assert_eq!(entries.len(), 2, "{entries:?}");
    assert_eq!(entries[0].action, plec_core::ActivityAction::Trashed);
    assert_eq!(entries[1].action, plec_core::ActivityAction::Created);
    assert_eq!(entries[1].subject, "Journaled idea");
    assert_eq!(entries[0].actor, CLIENT_NAME);
    assert_eq!(entries[0].session, entries[1].session);

    let summary = workspace
        .undo_activity_session(&entries[0].session)
        .expect("undo");
    assert_eq!(summary.undone, 2);
    assert!(!vault.join("Ideas").join("Journaled idea.md").exists());
    assert!(workspace.list_activity(10).expect("activity").len() == 2);
}

#[test]
fn bibtex_goes_in_and_out_through_the_server() {
    let directory = tempfile::tempdir().expect("tempdir");
    let (mut session, _) = McpSession::start(&directory.path().join("Vault"));
    let library = "@article{lovelace1843, title = {Notes on the Analytical Engine}, \
                   author = {Lovelace, Ada}, year = {1843}, journal = {Scientific Memoirs}, \
                   doi = {10.1000/notes.1843}}\n@misc{nameless, year = {2020}}";
    let imported = session.succeed("import_bibtex", json!({"bibtex": library}));
    assert_eq!(imported["created"].as_array().map(Vec::len), Some(1));
    assert_eq!(
        imported["created"][0]["title"],
        "Notes on the Analytical Engine"
    );
    assert_eq!(imported["existing"].as_array().map(Vec::len), Some(0));
    assert_eq!(imported["failed"][0]["key"], "nameless");

    let again = session.succeed("import_bibtex", json!({"bibtex": library}));
    assert_eq!(again["created"].as_array().map(Vec::len), Some(0));
    assert_eq!(again["existing"].as_array().map(Vec::len), Some(1));

    let exported = session.succeed("export_bibtex", json!({}));
    assert_eq!(exported["count"], 1);
    let bibtex = exported["bibtex"].as_str().expect("bibtex");
    assert!(
        bibtex.starts_with("@article{lovelace1843notes,"),
        "{bibtex}"
    );
    assert!(bibtex.contains("author = {Lovelace, Ada}"), "{bibtex}");
    assert!(bibtex.contains("doi = {10.1000/notes.1843}"), "{bibtex}");

    let one = session.succeed(
        "export_bibtex",
        json!({"ids": [imported["created"][0]["id"]]}),
    );
    assert_eq!(one["count"], 1);
    let none = session.fail("export_bibtex", json!({"ids": ["missing"]}));
    assert_eq!(none["code"], "not_found");
    let empty = session.fail("import_bibtex", json!({"bibtex": "nothing here"}));
    assert_eq!(empty["code"], "invalid_argument");
    let malformed = session.fail("import_doi", json!({"reference": "not a reference"}));
    assert_eq!(malformed["code"], "invalid_argument");
    session.finish();
}

#[test]
fn without_a_space_the_server_explains_and_exits() {
    let directory = tempfile::tempdir().expect("tempdir");
    let output = Command::new(env!("CARGO_BIN_EXE_plec-mcp"))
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
    let output = Command::new(env!("CARGO_BIN_EXE_plec-mcp"))
        .arg("--version")
        .output()
        .expect("run");
    assert!(output.status.success());
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        format!("plec-mcp {}", env!("CARGO_PKG_VERSION"))
    );
    let rejected = Command::new(env!("CARGO_BIN_EXE_plec-mcp"))
        .arg("--nonsense")
        .output()
        .expect("run");
    assert_eq!(rejected.status.code(), Some(2));
    assert!(rejected.stdout.is_empty());
}

const PROJECT_SPACE: &str = "\
version: 1
preset: project
types:
  - id: task
    name: Tasks
    singular: Task
    folder: Tasks
    view: kanban
    fields:
      - name: status
        kind: choice
        choices: [todo, doing, done]
        default: todo
      - name: due
        kind: date
      - name: done
        kind: checkbox
      - name: estimate
        kind: number
  - id: term
    name: Terms
    singular: Term
    folder: Terms
    fields:
      - name: aliases
        kind: list
";

fn schema_of<'a>(tools: &'a [Value], name: &str) -> &'a Value {
    &tools
        .iter()
        .find(|tool| tool["name"] == name)
        .unwrap_or_else(|| panic!("{name} is listed"))["inputSchema"]
}

#[test]
fn a_space_with_its_own_types_is_described_and_used_through_the_server() {
    let directory = tempfile::tempdir().expect("tempdir");
    let vault = directory.path().join("Project");
    std::fs::create_dir_all(&vault).expect("vault");
    std::fs::write(vault.join("space.yaml"), PROJECT_SPACE).expect("space.yaml");
    let (mut session, initialized) = McpSession::start(&vault);
    let info = &initialized["result"];
    assert_eq!(info["capabilities"]["tools"]["listChanged"], true);
    let instructions = info["instructions"].as_str().expect("instructions");
    for expected in [
        "describe_space",
        "- task (Tasks, folder Tasks)",
        "due (date YYYY-MM-DD)",
    ] {
        assert!(instructions.contains(expected), "{instructions}");
    }
    assert!(!instructions.contains("Pipeline"), "{instructions}");

    let listed = session.request("tools/list", json!({}));
    let tools = listed["result"]["tools"].as_array().expect("tools");
    let ids = json!(["task", "term"]);
    let create = schema_of(tools, "create_object");
    assert_eq!(
        create["$defs"]["NewObject"]["properties"]["type"]["enum"],
        ids
    );
    let fields = create["$defs"]["NewObject"]["properties"]["fields"]["description"]
        .as_str()
        .expect("fields description");
    assert!(
        fields.contains("task: status (todo | doing | done), due (date YYYY-MM-DD)"),
        "{fields}"
    );
    assert_eq!(
        schema_of(tools, "search")["properties"]["types"]["items"]["enum"],
        ids
    );
    assert_eq!(
        schema_of(tools, "list_objects")["properties"]["type"]["enum"],
        json!(["task", "term", null])
    );
    for tool in tools {
        assert!(
            !tool["inputSchema"].to_string().contains("x-plec"),
            "{tool}"
        );
    }

    let described = session.succeed("describe_space", json!({}));
    assert_eq!(described["preset"], "project");
    assert_eq!(described["source"], "file");
    assert_eq!(described["types"][0]["id"], "task");
    assert_eq!(described["types"][0]["view"], "kanban");
    assert_eq!(described["types"][0]["group_by"], "status");
    assert_eq!(described["types"][0]["fields"][1]["kind"], "date");
    assert_eq!(described["types"][0]["fields"][1]["label"], "Due");
    assert_eq!(
        described["types"][0]["fields"][0]["choices"],
        json!(["todo", "doing", "done"])
    );
    assert!(described.get("problems").is_none(), "{described}");

    let created = session.succeed(
        "create_object",
        json!({"objects": [
            {"type": "task", "title": "Write the release notes", "fields": {"due": "2026-12-20", "done": false, "estimate": 1.5}},
            {"type": "task", "title": "Tag the release", "fields": {"due": "2026-12-22", "done": true}},
            {"type": "term", "title": "Space description", "fields": {"aliases": ["space.yaml"]}, "body": "See [[Write the release notes]]."}
        ]}),
    );
    assert_eq!(created["created"].as_array().map(Vec::len), Some(3));
    assert_eq!(created["created"][0]["type"], "task");
    assert_eq!(
        created["created"][0]["path"],
        "Tasks/Write the release notes.md"
    );
    let task_id = created["created"][0]["id"].as_str().expect("id").to_owned();
    let read = session.succeed("get_object", json!({"id": task_id}));
    assert_eq!(read["fields"]["due"], "2026-12-20");
    assert_eq!(read["fields"]["done"], false);
    assert_eq!(read["fields"]["estimate"], 1.5);
    assert_eq!(read["fields"]["status"], "todo");
    assert_eq!(read["backlinks"][0]["type"], "term");

    let open_tasks = session.succeed(
        "list_objects",
        json!({"type": "task", "filters": {"done": false}}),
    );
    assert_eq!(open_tasks["total"], 1);
    assert_eq!(open_tasks["items"][0]["fields"]["done"], false);
    let by_due = session.succeed(
        "list_objects",
        json!({"type": "task", "sort_field": "due", "descending": true}),
    );
    assert_eq!(by_due["items"][0]["title"], "Tag the release");
    let found = session.succeed("search", json!({"query": "release", "types": ["term"]}));
    assert_eq!(found["count"], 1);

    let updated = session.succeed(
        "update_object",
        json!({"id": task_id, "expected_revision": read["revision"], "fields": {"done": true, "status": "done"}}),
    );
    assert_eq!(updated["fields"]["done"], true);
    let wrong_kind = session.fail(
        "update_object",
        json!({"id": task_id, "expected_revision": updated["revision"], "fields": {"due": true}}),
    );
    assert_eq!(wrong_kind["code"], "invalid_argument");

    let partial = session.succeed(
        "create_object",
        json!({"objects": [{"type": "paper", "title": "Not here"}]}),
    );
    assert_eq!(partial["failed_index"], 0);
    let message = partial["error"]["message"].as_str().expect("message");
    assert!(message.contains("task, term"), "{message}");
    let no_type = session.fail("list_objects", json!({"type": "nonsense"}));
    assert_eq!(no_type["code"], "invalid_argument");
    let no_papers = session.fail("import_arxiv", json!({"reference": "1706.03762"}));
    assert!(
        no_papers["message"]
            .as_str()
            .is_some_and(|text| text.contains("no papers")),
        "{no_papers}"
    );

    let mut extended = PROJECT_SPACE.to_owned();
    extended
        .push_str("  - id: person\n    name: People\n    singular: Person\n    folder: People\n");
    std::fs::write(vault.join("space.yaml"), extended).expect("edit");
    session.wait_for_notification("notifications/tools/list_changed");
    let relisted = session.request("tools/list", json!({}));
    let tools = relisted["result"]["tools"].as_array().expect("tools");
    assert_eq!(
        schema_of(tools, "search")["properties"]["types"]["items"]["enum"],
        json!(["task", "term", "person"])
    );

    std::fs::write(vault.join("space.yaml"), "types: [").expect("break");
    session.wait_for_notification("notifications/tools/list_changed");
    let flagged = session.succeed("list_objects", json!({"type": "task"}));
    assert_eq!(flagged["total"], 2);
    assert!(
        flagged["space_problems"][0]
            .as_str()
            .is_some_and(|text| text.contains("not valid YAML")),
        "{flagged}"
    );
    session.finish();
}
