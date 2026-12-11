use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use plec_core::arxiv::ArxivSource;
use plec_core::{
    ActivityAction, BuiltinKind, DescriptionSource, FieldDraft, FieldFilter, FieldKind, FieldPatch,
    FieldValue, Language, ListQuery, ObjectDraft, ObjectPatch, ObjectType, PlecError, PlecResult,
    RelationType, SpaceDescription, SpacePreset, SpaceSetup, TypeColor, TypeDraft, TypePatch,
    TypeView, VaultChange, VaultObserver, Workspace,
};
use tempfile::TempDir;

const PROJECT_YAML: &str = "\
version: 1
preset: project
types:
  - id: task
    name: Tasks
    singular: Task
    folder: Tasks
    icon: checkmark.circle
    color: green
    view: kanban
    fields:
      - name: status
        kind: choice
        choices: [todo, doing, done]
        default: todo
      - name: due
        label: Due date
        kind: date
      - name: done
        kind: checkbox
      - name: estimate
        kind: number
      - name: link
        kind: url
      - name: notes
        kind: long_text
  - id: module
    name: Modules
    singular: Module
    folder: Modules
    fields:
      - name: sources
        kind: list
  - id: idea
";

fn task() -> ObjectType {
    ObjectType::new("task").expect("task")
}

fn module() -> ObjectType {
    ObjectType::new("module").expect("module")
}

fn space_with(yaml: &str) -> (TempDir, PathBuf) {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Space");
    fs::create_dir_all(&root).expect("root");
    fs::write(root.join("space.yaml"), yaml).expect("space.yaml");
    (directory, root)
}

fn open(root: &Path) -> Arc<Workspace> {
    Workspace::open(root, Language::English).expect("open")
}

fn field(name: &str, value: FieldValue) -> (String, FieldValue) {
    (name.to_owned(), value)
}

fn draft(object_type: ObjectType, title: &str, fields: Vec<(String, FieldValue)>) -> ObjectDraft {
    let mut draft = ObjectDraft::titled(object_type, title);
    draft.fields = fields.into_iter().collect();
    draft
}

fn titles(workspace: &Workspace, query: ListQuery) -> Vec<String> {
    workspace
        .list_objects(&query)
        .expect("list")
        .items
        .into_iter()
        .map(|item| item.title)
        .collect()
}

#[derive(Default)]
struct Recorder {
    changes: Mutex<Vec<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: &[VaultChange]) {
        self.changes
            .lock()
            .expect("lock")
            .extend(changes.iter().cloned());
    }
}

fn wait_until(what: &str, mut condition: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !condition() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(25));
    }
}

#[test]
fn a_space_without_a_description_is_research_and_writes_nothing_new() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Research");
    let workspace =
        Workspace::open_with_starter_data(&root, Language::English, true).expect("open");
    let state = workspace.space();
    assert_eq!(state.source, DescriptionSource::Builtin);
    assert!(state.problems.is_empty());
    assert_eq!(state.revision, None);
    assert!(state.description.is_research());
    assert!(!root.join("space.yaml").exists());
    assert!(!root.join(".plec").join("space.cache.yaml").exists());
    let mut folders: Vec<String> = fs::read_dir(&root)
        .expect("read")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    folders.sort();
    assert_eq!(
        folders,
        vec![
            ".plec",
            "Attachments",
            "Boards",
            "Concepts",
            "Directions",
            "Ideas",
            "Papers"
        ]
    );
    let counts = workspace.type_counts().expect("counts");
    let listed: Vec<(String, u64)> = counts
        .iter()
        .map(|count| (count.object_type.to_string(), count.count))
        .collect();
    assert_eq!(
        listed,
        vec![
            ("paper".to_owned(), 0),
            ("concept".to_owned(), 0),
            ("idea".to_owned(), 1),
            ("direction".to_owned(), 7)
        ]
    );
}

#[test]
fn custom_types_get_folders_and_their_objects_are_plain_files() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    let state = workspace.space();
    assert_eq!(state.source, DescriptionSource::File);
    assert!(state.revision.is_some());
    assert!(root.join("Tasks").is_dir());
    assert!(root.join("Modules").is_dir());
    assert!(root.join("Ideas").is_dir());
    assert!(!root.join("Papers").exists());
    assert_eq!(
        fs::read_to_string(root.join(".plec/space.cache.yaml")).expect("cache"),
        PROJECT_YAML
    );

    let created = workspace
        .create_object(draft(
            task(),
            "Ship the release",
            vec![
                field("due", FieldValue::Text("2026-12-24".into())),
                field("done", FieldValue::Bool(false)),
                field("estimate", FieldValue::Text("2.5".into())),
                field("link", FieldValue::Text("https://plec.dev".into())),
            ],
        ))
        .expect("create task");
    assert_eq!(created.object_type, task());
    assert_eq!(created.path, "Tasks/Ship the release.md");
    assert_eq!(created.fields["status"], FieldValue::Text("todo".into()));
    assert_eq!(created.fields["due"], FieldValue::Date("2026-12-24".into()));
    assert_eq!(created.fields["done"], FieldValue::Bool(false));
    assert_eq!(created.fields["estimate"], FieldValue::Number(2.5));
    let text = fs::read_to_string(root.join(&created.path)).expect("file");
    let keys: Vec<&str> = text
        .lines()
        .skip(1)
        .take_while(|line| *line != "---")
        .filter_map(|line| line.split_once(':').map(|(key, _)| key))
        .filter(|key| !key.starts_with(' '))
        .collect();
    assert_eq!(
        keys,
        vec![
            "id", "type", "title", "status", "due", "done", "estimate", "link", "created",
            "updated"
        ]
    );
    assert!(text.contains("type: task\n"), "{text}");
    assert!(text.contains("due: 2026-12-24\n"), "{text}");
    assert!(text.contains("done: false\n"), "{text}");
    assert!(text.contains("estimate: 2.5\n"), "{text}");

    let reopened = open(&root);
    let detail = reopened.get_object(&created.id).expect("read back");
    assert_eq!(detail.fields, created.fields);

    let wrong = workspace
        .create_object(draft(
            task(),
            "Broken",
            vec![field("due", FieldValue::Text("someday".into()))],
        ))
        .expect_err("bad date");
    assert!(wrong.to_string().contains("expects a date"), "{wrong}");
    let unknown = workspace
        .create_object(draft(
            task(),
            "Unknown",
            vec![field("year", FieldValue::Integer(2024))],
        ))
        .expect_err("unknown field");
    assert!(
        unknown.to_string().contains("status, due, done"),
        "{unknown}"
    );
    let missing = workspace
        .create_object(ObjectDraft::titled(ObjectType::PAPER, "No papers here"))
        .expect_err("no paper type");
    assert!(
        missing.to_string().contains("task, module, idea"),
        "{missing}"
    );
}

#[test]
fn custom_objects_are_updated_renamed_trashed_and_restored() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    let target = workspace
        .create_object(draft(module(), "Sync engine", Vec::new()))
        .expect("module");
    let mut linking = draft(task(), "Fix the sync engine", Vec::new());
    linking.body = "Read [[Sync engine]] first.\n".to_owned();
    let linking = workspace.create_object(linking).expect("task");
    let idea = workspace
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Faster merges"))
        .expect("idea");
    workspace
        .link_objects(&idea.id, &target.id, RelationType::BuildsOn)
        .expect("relation");

    let detail = workspace.get_object(&target.id).expect("module");
    let kinds: Vec<(String, String)> = detail
        .backlinks
        .iter()
        .map(|backlink| (backlink.object_type.to_string(), backlink.kind.clone()))
        .collect();
    assert!(
        kinds.contains(&("task".to_owned(), "link".to_owned())),
        "{kinds:?}"
    );
    assert!(
        kinds.contains(&("idea".to_owned(), "builds_on".to_owned())),
        "{kinds:?}"
    );
    let links = workspace.get_object(&linking.id).expect("task").links;
    assert_eq!(
        links[0]
            .resolved
            .as_ref()
            .map(|found| found.object_type.clone()),
        Some(module())
    );

    let renamed = workspace
        .update_object(
            &target.id,
            ObjectPatch {
                title: Some("Sync core".to_owned()),
                fields: [(
                    "sources".to_owned(),
                    Some(FieldValue::List(vec!["src/sync.rs".into()])),
                )]
                .into_iter()
                .collect(),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("rename");
    assert_eq!(renamed.path, "Modules/Sync core.md");
    assert_eq!(
        workspace.get_object(&linking.id).expect("task").body,
        "Read [[Sync core]] first.\n"
    );
    let updated = workspace
        .update_object(
            &linking.id,
            ObjectPatch {
                fields: [
                    ("status".to_owned(), Some(FieldValue::Text("Doing".into()))),
                    ("done".to_owned(), Some(FieldValue::Text("yes".into()))),
                    ("estimate".to_owned(), Some(FieldValue::Integer(3))),
                ]
                .into_iter()
                .collect(),
                ..ObjectPatch::default()
            },
            &workspace.get_object(&linking.id).expect("task").revision,
        )
        .expect("update");
    assert_eq!(updated.fields["status"], FieldValue::Text("doing".into()));
    assert_eq!(updated.fields["done"], FieldValue::Bool(true));
    assert_eq!(updated.fields["estimate"], FieldValue::Number(3.0));
    assert!(
        fs::read_to_string(root.join(&updated.path))
            .expect("file")
            .contains("estimate: 3\n")
    );

    let trashed = workspace.trash_object(&linking.id).expect("trash");
    assert_eq!(trashed.object_type, Some(task()));
    assert!(trashed.trash_path.starts_with("Tasks/"));
    assert!(workspace.list_trash().expect("trash").len() == 1);
    let restored = workspace.restore_object(&linking.id).expect("restore");
    assert_eq!(restored.object_type, task());
    assert_eq!(restored.path, "Tasks/Fix the sync engine.md");

    let activity = workspace.list_activity(10).expect("activity");
    assert!(activity.is_empty());
    workspace.set_actor("Agent", "session");
    let made = workspace
        .create_object(draft(task(), "Journaled", Vec::new()))
        .expect("create");
    let entries = workspace.list_activity(10).expect("activity");
    assert_eq!(entries[0].action, ActivityAction::Created);
    assert_eq!(entries[0].object_type(), Some(task()));
    assert_eq!(entries[0].object_id.as_deref(), Some(made.id.as_str()));
}

#[test]
fn lists_filter_and_sort_by_custom_fields() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    for (title, due, done, estimate) in [
        ("Late", "2027-01-10", true, 1.0),
        ("Early", "2026-12-01", false, 8.0),
        ("Middle", "2026-12-15", false, 2.0),
    ] {
        workspace
            .create_object(draft(
                task(),
                title,
                vec![
                    field("due", FieldValue::Date(due.into())),
                    field("done", FieldValue::Bool(done)),
                    field("estimate", FieldValue::Number(estimate)),
                ],
            ))
            .expect("task");
    }
    workspace
        .create_object(draft(task(), "Undated", Vec::new()))
        .expect("task");
    let by_due = titles(
        &workspace,
        ListQuery {
            object_type: Some(task()),
            sort_field: Some("due".to_owned()),
            ..ListQuery::default()
        },
    );
    assert_eq!(by_due, vec!["Early", "Middle", "Late", "Undated"]);
    let by_estimate = titles(
        &workspace,
        ListQuery {
            object_type: Some(task()),
            sort_field: Some("estimate".to_owned()),
            descending: true,
            ..ListQuery::default()
        },
    );
    assert_eq!(by_estimate, vec!["Early", "Middle", "Late", "Undated"]);
    let open_tasks = titles(
        &workspace,
        ListQuery {
            object_type: Some(task()),
            field_filters: vec![FieldFilter {
                name: "done".to_owned(),
                value: FieldValue::Bool(false),
            }],
            ..ListQuery::default()
        },
    );
    assert_eq!(open_tasks, vec!["Early", "Middle", "Undated"]);
    let todo = titles(
        &workspace,
        ListQuery {
            field_filters: vec![FieldFilter {
                name: "status".to_owned(),
                value: FieldValue::Text("TODO".into()),
            }],
            ..ListQuery::default()
        },
    );
    assert_eq!(todo.len(), 4);
    let summary = workspace
        .list_objects(&ListQuery {
            object_type: Some(task()),
            sort_field: Some("due".to_owned()),
            limit: 1,
            ..ListQuery::default()
        })
        .expect("list")
        .items
        .remove(0);
    assert_eq!(summary.fields["due"], FieldValue::Date("2026-12-01".into()));
    assert_eq!(summary.fields["done"], FieldValue::Bool(false));
    assert_eq!(summary.fields["estimate"], FieldValue::Number(8.0));
    let rejected = workspace
        .list_objects(&ListQuery {
            sort_field: Some("not a field".to_owned()),
            ..ListQuery::default()
        })
        .expect_err("bad field");
    assert!(matches!(rejected, PlecError::InvalidArgument(_)));
}

#[test]
fn hand_written_files_are_read_leniently_and_keep_unknown_keys() {
    let (_directory, root) = space_with(PROJECT_YAML);
    fs::create_dir_all(root.join("Tasks")).expect("folder");
    fs::create_dir_all(root.join("Modules")).expect("folder");
    fs::write(
        root.join("Tasks/By hand.md"),
        "---\ntitle: By hand\ndone: yes\ndue: 2026-03-04T09:00:00\nestimate: \"4\"\nstatus: nonsense\nmood: calm\n---\nBody\n",
    )
    .expect("file");
    fs::write(
        root.join("Tasks/Foreign.md"),
        "---\ntype: chore\ntitle: Foreign type\n---\n",
    )
    .expect("file");
    fs::write(root.join("Modules/No type.md"), "Plain text\n").expect("file");
    let workspace = open(&root);
    let page = workspace
        .list_objects(&ListQuery {
            object_type: Some(task()),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(page.total, 2);
    let by_hand = page
        .items
        .iter()
        .find(|item| item.title == "By hand")
        .expect("by hand");
    let detail = workspace.get_object(&by_hand.id).expect("detail");
    assert_eq!(detail.fields["done"], FieldValue::Bool(true));
    assert_eq!(detail.fields["due"], FieldValue::Date("2026-03-04".into()));
    assert_eq!(detail.fields["estimate"], FieldValue::Number(4.0));
    assert_eq!(detail.fields["status"], FieldValue::Text("todo".into()));
    let updated = workspace
        .update_object(
            &detail.id,
            ObjectPatch {
                body: Some("Changed\n".to_owned()),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("update");
    let text = fs::read_to_string(root.join(&updated.path)).expect("file");
    assert!(text.contains("mood: calm"), "{text}");
    assert!(text.contains("type: task"), "{text}");
    let modules = workspace
        .list_objects(&ListQuery {
            object_type: Some(module()),
            ..ListQuery::default()
        })
        .expect("list");
    assert_eq!(modules.items[0].title, "No type");
}

#[test]
fn removing_a_field_from_the_description_keeps_the_values_in_files() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    let created = workspace
        .create_object(draft(
            task(),
            "Keep my estimate",
            vec![field("estimate", FieldValue::Number(5.0))],
        ))
        .expect("task");
    workspace
        .remove_field(&task(), "estimate")
        .expect("remove field");
    let detail = workspace.get_object(&created.id).expect("detail");
    assert!(!detail.fields.contains_key("estimate"));
    let changed = workspace
        .update_object(
            &created.id,
            ObjectPatch {
                body: Some("New body\n".to_owned()),
                ..ObjectPatch::default()
            },
            &detail.revision,
        )
        .expect("update");
    let text = fs::read_to_string(root.join(&changed.path)).expect("file");
    assert!(text.contains("estimate: 5"), "{text}");
    let built_in = workspace
        .remove_field(&ObjectType::IDEA, "status")
        .expect_err("built in");
    assert!(built_in.to_string().contains("built in"), "{built_in}");
}

#[test]
fn an_invalid_description_falls_back_to_the_last_valid_one() {
    let (_directory, root) = space_with(PROJECT_YAML);
    open(&root);
    let broken = "types:\n  - id: task\n    folder: Tasks\n    fields:\n      - name: x\n        kind: rich\n";
    fs::write(root.join("space.yaml"), broken).expect("break");
    let workspace = open(&root);
    let state = workspace.space();
    assert_eq!(state.source, DescriptionSource::Cache);
    assert!(
        state
            .problems
            .iter()
            .any(|problem| problem.contains("unknown kind 'rich'")),
        "{:?}",
        state.problems
    );
    assert!(state.description.has_type(&task()));
    assert_eq!(
        fs::read_to_string(root.join("space.yaml")).expect("kept"),
        broken
    );
    let refused = workspace
        .add_field(
            &task(),
            FieldDraft {
                label: "Owner".to_owned(),
                kind: FieldKind::Text,
                choices: Vec::new(),
                default_choice: None,
            },
        )
        .expect_err("invalid file is not overwritten");
    assert!(refused.to_string().contains("fix it"), "{refused}");
    assert_eq!(
        fs::read_to_string(root.join("space.yaml")).expect("kept"),
        broken
    );

    let (_other, fresh) = space_with("types: [unclosed");
    let fallback = open(&fresh).space();
    assert_eq!(fallback.source, DescriptionSource::Fallback);
    assert!(fallback.description.is_research());
    assert!(fallback.problems[0].contains("not valid YAML"));
}

#[test]
fn editing_the_description_by_hand_is_picked_up_live() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    workspace.start_watching().expect("watch");
    let extended = format!(
        "{PROJECT_YAML}  - id: person\n    name: People\n    singular: Person\n    folder: People\n"
    );
    fs::write(root.join("space.yaml"), extended).expect("edit");
    let person = ObjectType::new("person").expect("person");
    wait_until("the new type", || {
        workspace.space_description().has_type(&person)
    });
    wait_until("a space change", || {
        recorder
            .changes
            .lock()
            .expect("lock")
            .contains(&VaultChange::SpaceChanged)
    });
    assert!(root.join("People").is_dir());
    fs::write(root.join("People/Ada.md"), "---\ntitle: Ada\n---\n").expect("person");
    wait_until("the person to be indexed", || {
        workspace
            .list_objects(&ListQuery {
                object_type: Some(person.clone()),
                ..ListQuery::default()
            })
            .is_ok_and(|page| page.total == 1)
    });
    fs::write(root.join("space.yaml"), "types: [").expect("break");
    wait_until("the problem to be reported", || {
        !workspace.space().problems.is_empty()
    });
    assert!(workspace.space_description().has_type(&person));
    workspace.stop_watching();
}

#[test]
fn the_description_is_replaced_only_against_the_current_revision() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Research");
    let workspace = Workspace::open(&root, Language::English).expect("open");
    let mut description = (*workspace.space_description()).clone();
    description.types[2].hidden = true;
    description.types[0].name = Some("Reading".to_owned());
    let conflict = workspace
        .replace_space(description.clone(), Some("stale"))
        .expect_err("stale revision");
    assert!(matches!(conflict, PlecError::RevisionConflict { .. }));
    let state = workspace.replace_space(description, None).expect("replace");
    assert_eq!(state.source, DescriptionSource::File);
    let text = fs::read_to_string(root.join("space.yaml")).expect("written");
    assert!(text.contains("hidden: true"), "{text}");
    assert!(text.contains("name: Reading"), "{text}");
    assert!(state.description.types[2].hidden);
    let mut invalid = (*state.description).clone();
    invalid.types[1].id = ObjectType::PAPER;
    let refused = workspace
        .replace_space(invalid, state.revision.as_deref())
        .expect_err("duplicate ids");
    assert!(refused.to_string().contains("listed twice"), "{refused}");
}

#[test]
fn tabs_and_fields_are_added_changed_moved_and_removed() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Research");
    let workspace = Workspace::open(&root, Language::English).expect("open");
    let added = workspace
        .add_type(TypeDraft {
            name: "Reading list".to_owned(),
            singular: "Book".to_owned(),
            icon: Some("books.vertical".to_owned()),
            color: Some(TypeColor::Teal),
            view: Some(TypeView::Table),
            fields: vec![FieldDraft {
                label: "Finished on".to_owned(),
                kind: FieldKind::Date,
                choices: Vec::new(),
                default_choice: None,
            }],
        })
        .expect("add type");
    assert_eq!(added.id.as_str(), "book");
    assert_eq!(added.folder, "Reading list");
    assert_eq!(added.fields[0].name, "finished_on");
    assert!(root.join("Reading list").is_dir());
    let russian = workspace
        .add_type(TypeDraft {
            name: "Задачи".to_owned(),
            singular: "Задача".to_owned(),
            icon: None,
            color: None,
            view: None,
            fields: Vec::new(),
        })
        .expect("russian type");
    assert_eq!(russian.id.as_str(), "zadacha");
    assert_eq!(russian.folder, "Задачи");

    let status = workspace
        .add_field(
            &added.id,
            FieldDraft {
                label: "Status".to_owned(),
                kind: FieldKind::Choice,
                choices: vec!["Want".into(), "Reading".into(), "Done".into()],
                default_choice: Some("want".into()),
            },
        )
        .expect("add field");
    assert_eq!(status.choices, vec!["want", "reading", "done"]);
    let relabelled = workspace
        .update_field(
            &added.id,
            "status",
            FieldPatch {
                label: Some("Shelf".to_owned()),
                ..FieldPatch::default()
            },
        )
        .expect("relabel");
    assert_eq!(relabelled.label.as_deref(), Some("Shelf"));
    let changed = workspace
        .update_type(
            &added.id,
            TypePatch {
                name: Some("Books".to_owned()),
                view: Some(TypeView::Kanban),
                group_by: Some("status".to_owned()),
                ..TypePatch::default()
            },
        )
        .expect("update type");
    assert_eq!(changed.name.as_deref(), Some("Books"));
    assert_eq!(changed.folder, "Reading list");
    let hidden = workspace
        .update_type(
            &ObjectType::CONCEPT,
            TypePatch {
                hidden: Some(true),
                ..TypePatch::default()
            },
        )
        .expect("hide");
    assert!(hidden.hidden);
    let moved = workspace.move_type(&added.id, 0).expect("move");
    assert_eq!(moved.description.types[0].id, added.id);

    workspace
        .create_object(ObjectDraft::titled(added.id.clone(), "Dune"))
        .expect("book");
    let busy = workspace.remove_type(&added.id).expect_err("has objects");
    assert!(busy.to_string().contains("still has 1"), "{busy}");
    let builtin = workspace
        .remove_type(&ObjectType::IDEA)
        .expect_err("built in");
    assert!(builtin.to_string().contains("hide it"), "{builtin}");
    let removed = workspace.remove_type(&russian.id).expect("remove empty");
    assert!(!removed.description.has_type(&russian.id));
    assert!(root.join("Задачи").is_dir());

    let text = fs::read_to_string(root.join("space.yaml")).expect("space.yaml");
    let reparsed = SpaceDescription::parse(&text).expect("valid");
    assert_eq!(reparsed, *workspace.space_description());
    assert!(reparsed.type_definition(&ObjectType::PAPER).is_some());
}

#[test]
fn spaces_are_created_from_presets() {
    let directory = tempfile::tempdir().expect("tempdir");
    let code = directory.path().join("my-app");
    fs::create_dir_all(&code).expect("code folder");
    let project_root = directory.path().join("Memory");
    let project = Workspace::create_space(
        &project_root,
        SpacePreset::Project,
        Language::Russian,
        &SpaceSetup {
            seeds_starter_data: true,
            project_root: Some(code.clone()),
        },
    )
    .expect("project space");
    let description = project.space_description();
    assert_eq!(description.preset.as_deref(), Some("project"));
    assert_eq!(
        description
            .project
            .as_ref()
            .and_then(|settings| settings.root.as_deref()),
        Some("../my-app")
    );
    assert_eq!(
        description.types[0].display_name(Language::Russian),
        "Обзор"
    );
    for folder in ["Overview", "Modules", "Decisions", "Terms", "Tasks"] {
        assert!(project_root.join(folder).is_dir(), "{folder}");
    }
    assert!(!project_root.join("Ideas").exists());
    let ideas = project
        .add_type(TypeDraft {
            name: "Ideas".to_owned(),
            singular: "Idea".to_owned(),
            icon: None,
            color: None,
            view: None,
            fields: Vec::new(),
        })
        .expect("a tab named like a built-in one");
    assert_eq!(ideas.id.as_str(), "idea_2");
    assert_eq!(ideas.folder, "Ideas 2");
    assert_eq!(ideas.builtin, None);
    assert_eq!(project.counts().expect("counts").boards, 0);
    let created = project
        .create_object(ObjectDraft::titled(
            ObjectType::new("decision").expect("decision"),
            "Use Rust",
        ))
        .expect("decision");
    assert_eq!(
        created.fields["status"],
        FieldValue::Text("accepted".into())
    );
    let again = Workspace::create_space(
        &project_root,
        SpacePreset::Blank,
        Language::English,
        &SpaceSetup::default(),
    )
    .err()
    .expect("existing description");
    assert!(again.to_string().contains("already has"), "{again}");

    let blank_root = directory.path().join("Blank");
    let blank = Workspace::create_space(
        &blank_root,
        SpacePreset::Blank,
        Language::English,
        &SpaceSetup::default(),
    )
    .expect("blank space");
    assert_eq!(blank.type_definitions().len(), 1);
    assert!(blank_root.join("Notes").is_dir());

    let research_root = directory.path().join("Research");
    let research = Workspace::create_space(
        &research_root,
        SpacePreset::Research,
        Language::English,
        &SpaceSetup {
            seeds_starter_data: true,
            project_root: None,
        },
    )
    .expect("research");
    assert!(!research_root.join("space.yaml").exists());
    assert_eq!(research.counts().expect("counts").directions, 7);
}

struct NoNetwork;

impl ArxivSource for NoNetwork {
    fn metadata_xml(&self, _arxiv_id: &str) -> PlecResult<String> {
        Err(PlecError::Network("offline".to_owned()))
    }

    fn pdf(&self, _arxiv_id: &str) -> PlecResult<Vec<u8>> {
        Err(PlecError::Network("offline".to_owned()))
    }
}

#[test]
fn paper_tools_need_the_paper_type_and_export_shows_custom_tabs() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    let refused = workspace
        .import_arxiv(&NoNetwork, "1706.03762")
        .expect_err("no papers");
    assert!(refused.to_string().contains("no papers"), "{refused}");
    let bibtex = workspace
        .import_bibtex("@article{a, title = {A}}")
        .expect_err("no papers");
    assert!(bibtex.to_string().contains("no papers"), "{bibtex}");
    workspace
        .create_object(draft(
            task(),
            "Write docs",
            vec![field("due", FieldValue::Date("2026-12-20".into()))],
        ))
        .expect("task");
    let html = workspace
        .export_html("Project", Language::English)
        .expect("export");
    assert!(html.contains("<li><b>1</b>Tasks</li>"), "{html}");
    assert!(html.contains("id=\"type-task\""), "{html}");
    assert!(html.contains("Due date: 2026-12-20"), "{html}");
    assert!(!html.contains("id=\"papers\""), "{html}");
    assert!(html.contains("id=\"ideas\""), "{html}");
}

#[test]
fn built_in_types_can_gain_fields_in_a_description() {
    let yaml = "types:\n- id: paper\n  fields:\n  - name: read_on\n    kind: date\n  - name: rating\n    kind: number\n- id: concept\n";
    let (_directory, root) = space_with(yaml);
    let workspace = open(&root);
    let paper = workspace
        .type_definition(&ObjectType::PAPER)
        .expect("paper");
    assert_eq!(paper.builtin, Some(BuiltinKind::Paper));
    assert_eq!(paper.fields.len(), 15);
    assert!(paper.fields[..13].iter().all(|field| field.builtin));
    let created = workspace
        .create_object(draft(
            ObjectType::PAPER,
            "Rated paper",
            vec![
                field("rating", FieldValue::Number(4.5)),
                field("year", FieldValue::Integer(2020)),
            ],
        ))
        .expect("paper");
    let text = fs::read_to_string(root.join(&created.path)).expect("file");
    let year_at = text.find("year:").expect("year");
    let status_at = text.find("status:").expect("status");
    let rating_at = text.find("rating:").expect("rating");
    assert!(year_at < status_at && status_at < rating_at, "{text}");
}

#[test]
fn renaming_or_hiding_a_tab_keeps_the_index_and_new_fields_rebuild_it() {
    let (_directory, root) = space_with(PROJECT_YAML);
    let workspace = open(&root);
    workspace
        .create_object(draft(task(), "Indexed once", Vec::new()))
        .expect("task");
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    let take = || std::mem::take(&mut *recorder.changes.lock().expect("lock"));

    workspace
        .update_type(
            &task(),
            TypePatch {
                name: Some("Chores".to_owned()),
                hidden: Some(true),
                ..TypePatch::default()
            },
        )
        .expect("rename");
    workspace.move_type(&module(), 0).expect("move");
    let cosmetic = take();
    assert!(
        cosmetic.contains(&VaultChange::SpaceChanged),
        "{cosmetic:?}"
    );
    assert!(
        !cosmetic.contains(&VaultChange::IndexRebuilt),
        "{cosmetic:?}"
    );

    workspace
        .add_field(
            &task(),
            FieldDraft {
                label: "Owner".to_owned(),
                kind: FieldKind::Text,
                choices: Vec::new(),
                default_choice: None,
            },
        )
        .expect("field");
    let structural = take();
    assert!(
        structural.contains(&VaultChange::IndexRebuilt),
        "{structural:?}"
    );
    assert_eq!(
        titles(
            &workspace,
            ListQuery {
                object_type: Some(task()),
                ..ListQuery::default()
            }
        ),
        vec!["Indexed once"]
    );
}
