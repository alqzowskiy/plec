use std::fs;
use std::sync::{Arc, Mutex};

use plec_ffi::{
    BuiltinKind, DescriptionSource, Field, FieldDraft, FieldKind, FieldPatch, FieldValue, Language,
    ListQuery, ObjectDraft, ObjectType, PlecFailure, SortKey, SpacePreset, TypeColor, TypeDraft,
    TypePatch, TypeView, VaultChange, VaultObserver, Workspace, field_specs, humanized_field_name,
    preset_space_description,
};
use plec_ffi::{FieldFilter, ObjectPatch};

#[derive(Default)]
struct Recorder {
    seen: Mutex<Vec<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: Vec<VaultChange>) {
        self.seen.lock().expect("lock").extend(changes);
    }
}

fn query(object_type: Option<ObjectType>) -> ListQuery {
    ListQuery {
        object_type,
        direction: None,
        tag: None,
        status: None,
        stance: None,
        sort: SortKey::Title,
        descending: false,
        limit: 0,
        offset: 0,
        field_filters: Vec::new(),
        sort_field: None,
    }
}

fn field(name: &str, value: FieldValue) -> Field {
    Field {
        name: name.to_owned(),
        value,
    }
}

#[test]
fn a_project_space_exposes_its_types_through_the_bindings() {
    let directory = tempfile::tempdir().expect("tempdir");
    let code = directory.path().join("app");
    fs::create_dir_all(&code).expect("code");
    let path = directory.path().join("Memory");
    let workspace = Workspace::create(
        path.display().to_string(),
        SpacePreset::Project,
        Language::English,
        false,
        Some(code.display().to_string()),
    )
    .expect("create");
    let status = workspace.space();
    assert_eq!(status.source, DescriptionSource::File);
    assert!(status.problems.is_empty());
    assert!(status.revision.is_some());
    assert_eq!(status.description.project_root.as_deref(), Some("../app"));
    let ids: Vec<String> = workspace
        .type_definitions()
        .into_iter()
        .map(|definition| definition.id.as_str().to_owned())
        .collect();
    assert_eq!(ids, vec!["overview", "module", "decision", "term", "task"]);
    let task = ObjectType::new("task").expect("task");
    let definition = workspace.type_definition(task.clone()).expect("task type");
    assert_eq!(definition.view, TypeView::Kanban);
    assert_eq!(definition.kanban_field.as_deref(), Some("status"));
    assert_eq!(definition.fields[0].kind, FieldKind::Choice);
    assert_eq!(definition.fields[1].display_label, "Sources");
    assert!(field_specs(task.clone()).is_empty());

    let due = workspace
        .add_field(
            task.clone(),
            FieldDraft {
                label: "Due date".to_owned(),
                kind: FieldKind::Date,
                choices: Vec::new(),
                default_choice: None,
            },
        )
        .expect("add field");
    assert_eq!(due.name, "due_date");
    let done = workspace
        .add_field(
            task.clone(),
            FieldDraft {
                label: "Done".to_owned(),
                kind: FieldKind::Checkbox,
                choices: Vec::new(),
                default_choice: None,
            },
        )
        .expect("add field");
    let points = workspace
        .add_field(
            task.clone(),
            FieldDraft {
                label: "Points".to_owned(),
                kind: FieldKind::Number,
                choices: Vec::new(),
                default_choice: None,
            },
        )
        .expect("add field");

    let created = workspace
        .create_object(ObjectDraft {
            object_type: task.clone(),
            title: "Ship".to_owned(),
            fields: vec![
                field(
                    &due.name,
                    FieldValue::Date {
                        value: "2026-12-31".to_owned(),
                    },
                ),
                field(&done.name, FieldValue::Bool { value: false }),
                field(&points.name, FieldValue::Number { value: 2.5 }),
            ],
            tags: Vec::new(),
            body: String::new(),
        })
        .expect("create");
    assert_eq!(created.object_type, task);
    let value_of = |name: &str| {
        created
            .fields
            .iter()
            .find(|field| field.name == name)
            .map(|field| field.value.clone())
    };
    assert_eq!(
        value_of("due_date"),
        Some(FieldValue::Date {
            value: "2026-12-31".to_owned()
        })
    );
    assert_eq!(value_of("done"), Some(FieldValue::Bool { value: false }));
    assert_eq!(value_of("points"), Some(FieldValue::Number { value: 2.5 }));
    assert_eq!(
        value_of("status"),
        Some(FieldValue::Text {
            value: "todo".to_owned()
        })
    );
    let updated = workspace
        .update_object(
            created.id.clone(),
            ObjectPatch {
                title: None,
                changed_fields: vec![field("done", FieldValue::Bool { value: true })],
                cleared_fields: vec!["points".to_owned()],
                tags: None,
                body: None,
            },
            created.revision.clone(),
        )
        .expect("update");
    assert!(
        updated
            .fields
            .iter()
            .any(|field| field.value == FieldValue::Bool { value: true })
    );
    let finished = workspace
        .list_objects(ListQuery {
            field_filters: vec![FieldFilter {
                name: "done".to_owned(),
                value: FieldValue::Bool { value: true },
            }],
            ..query(Some(task.clone()))
        })
        .expect("list");
    assert_eq!(finished.total, 1);
    let counts = workspace.type_counts().expect("counts");
    assert_eq!(
        counts
            .iter()
            .find(|count| count.object_type == task)
            .map(|count| count.count),
        Some(1)
    );
}

#[test]
fn tabs_are_edited_and_the_description_replaced_through_the_bindings() {
    let directory = tempfile::tempdir().expect("tempdir");
    let path = directory.path().join("Research");
    let workspace =
        Workspace::open(path.display().to_string(), Language::English, false).expect("open");
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    let status = workspace.space();
    assert_eq!(status.source, DescriptionSource::Builtin);
    assert_eq!(status.revision, None);
    assert_eq!(
        status.description.types[0].builtin,
        Some(BuiltinKind::Paper)
    );
    assert!(!path.join("space.yaml").exists());

    let added = workspace
        .add_type(TypeDraft {
            name: "People".to_owned(),
            singular: "Person".to_owned(),
            icon: Some("person".to_owned()),
            color: Some(TypeColor::Pink),
            view: None,
            fields: Vec::new(),
        })
        .expect("add type");
    assert_eq!(added.id.as_str(), "person");
    assert!(path.join("space.yaml").is_file());
    assert!(
        recorder
            .seen
            .lock()
            .expect("lock")
            .contains(&VaultChange::SpaceChanged)
    );
    let renamed = workspace
        .update_type(
            added.id.clone(),
            TypePatch {
                name: Some("Contacts".to_owned()),
                ..TypePatch::default()
            },
        )
        .expect("rename");
    assert_eq!(renamed.name.as_deref(), Some("Contacts"));
    let field = workspace
        .add_field(
            added.id.clone(),
            FieldDraft {
                label: "Role".to_owned(),
                kind: FieldKind::Choice,
                choices: vec!["Owner".to_owned(), "Reviewer".to_owned()],
                default_choice: None,
            },
        )
        .expect("field");
    let relabelled = workspace
        .update_field(
            added.id.clone(),
            field.name.clone(),
            FieldPatch {
                label: Some("Part".to_owned()),
                ..FieldPatch::default()
            },
        )
        .expect("relabel");
    assert_eq!(relabelled.display_label, "Part");
    workspace
        .move_type(added.id.clone(), 0)
        .expect("move first");
    workspace
        .remove_field(added.id.clone(), field.name)
        .expect("remove field");

    let mut current = workspace.space();
    current.description.types[1].hidden = true;
    let stale = workspace
        .replace_space(current.description.clone(), Some("stale".to_owned()))
        .expect_err("stale");
    assert!(matches!(stale, PlecFailure::RevisionConflict { .. }));
    let replaced = workspace
        .replace_space(current.description, current.revision)
        .expect("replace");
    assert!(replaced.description.types[1].hidden);
    assert_eq!(replaced.description.types[0].id.as_str(), "person");
    let removed = workspace.remove_type(added.id).expect("remove type");
    assert_eq!(removed.description.types.len(), 4);

    let preview = preset_space_description(SpacePreset::Blank, Language::Russian);
    assert_eq!(preview.types[0].name.as_deref(), Some("Заметки"));
    assert_eq!(humanized_field_name("due_date".to_owned()), "Due date");
    assert!(ObjectType::new("not valid").is_err());
    assert_eq!(ObjectType::PAPER.as_str(), "paper");
}
