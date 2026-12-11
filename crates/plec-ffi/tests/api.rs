use std::fs;
use std::sync::{Arc, Mutex};

use plec_ffi::{
    BoardNode, BoardNodeKind, Field, FieldKind, FieldPlacement, FieldValue, Language, ListQuery,
    ObjectDraft, ObjectPatch, ObjectType, PdfDownloadObserver, PlecFailure, SortKey, VaultChange,
    VaultObserver, Workspace, board_metrics, core_version, field_specs, fold_into_body,
    new_board_element_id,
};
use tempfile::TempDir;

fn open_vault() -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let path = directory.path().join("Vault").display().to_string();
    let workspace = Workspace::open(path, Language::English, true).expect("open");
    (directory, workspace)
}

fn everything() -> ListQuery {
    ListQuery {
        object_type: None,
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

fn paper_draft(title: &str) -> ObjectDraft {
    ObjectDraft {
        object_type: ObjectType::PAPER,
        title: title.to_owned(),
        fields: vec![Field {
            name: "year".into(),
            value: FieldValue::Integer { value: 2024 },
        }],
        tags: vec!["diversity".into()],
        body: "Body".into(),
    }
}

#[derive(Default)]
struct Recorder {
    seen: Mutex<Vec<VaultChange>>,
}

impl VaultObserver for Recorder {
    fn vault_changed(&self, changes: Vec<VaultChange>) {
        self.seen.lock().expect("lock").extend(changes);
    }
}

#[test]
fn objects_round_trip_through_the_binding_types() {
    let (_directory, workspace) = open_vault();
    let counts = workspace.counts().expect("counts");
    assert_eq!(
        (
            counts.directions,
            counts.ideas,
            counts.boards,
            counts.trashed
        ),
        (7, 1, 2, 0)
    );

    let created = workspace
        .create_object(paper_draft("Bound paper"))
        .expect("create");
    assert_eq!(created.object_type, ObjectType::PAPER);
    assert!(created.fields.contains(&Field {
        name: "year".into(),
        value: FieldValue::Integer { value: 2024 },
    }));
    assert!(created.fields.contains(&Field {
        name: "status".into(),
        value: FieldValue::Text {
            value: "to_read".into()
        },
    }));

    let patch = ObjectPatch {
        title: None,
        changed_fields: vec![Field {
            name: "authors".into(),
            value: FieldValue::List {
                values: vec!["Ada".into()],
            },
        }],
        cleared_fields: vec!["year".into()],
        tags: None,
        body: None,
    };
    let updated = workspace
        .update_object(created.id.clone(), patch.clone(), created.revision.clone())
        .expect("update");
    assert!(updated.fields.iter().all(|field| field.name != "year"));
    assert_eq!(updated.tags, vec!["diversity"]);

    let conflict = workspace.update_object(created.id.clone(), patch, created.revision.clone());
    assert_eq!(
        conflict,
        Err(PlecFailure::RevisionConflict {
            message: format!(
                "revision conflict, current revision is {}",
                updated.revision
            ),
            current_revision: updated.revision.clone(),
        })
    );
    assert!(matches!(
        workspace.get_object("missing".into()),
        Err(PlecFailure::NotFound { .. })
    ));

    let papers = workspace
        .list_objects(ListQuery {
            object_type: Some(ObjectType::PAPER),
            ..everything()
        })
        .expect("list");
    assert_eq!(papers.total, 1);
    assert_eq!(papers.items[0].preview, "Body");
    assert_eq!(workspace.list_objects(everything()).expect("list").total, 9);
    assert_eq!(
        workspace
            .search("bound".into(), vec![], 10)
            .expect("search")
            .len(),
        1
    );
    assert_eq!(
        workspace.suggest("bou".into(), 5).expect("suggest")[0].link_target,
        "Bound paper"
    );

    let resolved = workspace
        .resolve_link("bound PAPER".into())
        .expect("resolve");
    assert_eq!(resolved.map(|found| found.id), Some(created.id.clone()));
    assert_eq!(
        workspace.resolve_link("nothing".into()).expect("resolve"),
        None
    );

    let graph = workspace.graph(0).expect("graph");
    assert_eq!(graph.total_nodes, 9);
    assert_eq!(graph.nodes.len(), 9);

    let entry = workspace.trash_object(created.id.clone()).expect("trash");
    assert!(!entry.is_board);
    assert_eq!(workspace.counts().expect("counts").trashed, 1);
    assert_eq!(
        workspace.restore_object(created.id).expect("restore").title,
        "Bound paper"
    );
}

#[test]
fn observers_receive_changes_made_through_the_binding() {
    let (_directory, workspace) = open_vault();
    let recorder = Arc::new(Recorder::default());
    workspace.subscribe(recorder.clone());
    let created = workspace
        .create_object(paper_draft("Observed"))
        .expect("create");
    assert_eq!(
        *recorder.seen.lock().expect("lock"),
        vec![VaultChange::ObjectChanged { id: created.id }]
    );
    workspace.unsubscribe_all();
    workspace
        .create_object(paper_draft("Unobserved"))
        .expect("create");
    assert_eq!(recorder.seen.lock().expect("lock").len(), 1);
}

#[test]
fn boards_keep_foreign_data_when_saved_from_the_interface() {
    let (directory, workspace) = open_vault();
    let board_file = directory.path().join("Vault/Boards/Pipeline.canvas");
    let original = fs::read_to_string(&board_file).expect("read");
    let with_foreign_keys = original
        .replacen(
            "\"nodes\": [",
            "\"metadata\": {\"plugin\": 1},\n\t\"nodes\": [",
            1,
        )
        .replacen(
            "\"type\": \"group\",",
            "\"type\": \"group\",\n\t\t\t\"styleAttributes\": {\"border\": \"dashed\"},",
            1,
        );
    assert_ne!(with_foreign_keys, original);
    fs::write(&board_file, with_foreign_keys).expect("write");
    workspace.refresh().expect("refresh");

    let paper = workspace
        .create_object(paper_draft("On the board"))
        .expect("create");
    let document = workspace.read_board("Pipeline".into()).expect("read board");
    assert_eq!(document.nodes.len(), 5);
    assert!(
        document
            .nodes
            .iter()
            .all(|node| node.kind == BoardNodeKind::Section)
    );
    assert_eq!(document.edges.len(), 4);
    assert_eq!(document.nodes[0].stage.as_deref(), Some("diagnose"));

    let metrics = board_metrics();
    let mut nodes = document.nodes.clone();
    nodes[0].x -= 40;
    nodes.push(BoardNode {
        id: new_board_element_id(),
        kind: BoardNodeKind::Object,
        x: nodes[0].x + metrics.section_padding,
        y: nodes[0].y + metrics.section_padding,
        width: metrics.object_card_width,
        height: metrics.object_card_height,
        color: None,
        text: None,
        file: Some(paper.path.clone()),
        url: None,
        label: None,
        object_id: Some(paper.id.clone()),
        stage: None,
        card: None,
    });
    let saved = workspace
        .save_board(
            "Pipeline".into(),
            nodes.clone(),
            document.edges.clone(),
            document.revision.clone(),
        )
        .expect("save");
    assert_ne!(saved.revision, document.revision);
    let card = saved
        .nodes
        .last()
        .expect("card")
        .card
        .clone()
        .expect("card content");
    assert_eq!(card.title, "On the board");
    assert_eq!(card.preview, "Body");

    let on_disk = fs::read_to_string(&board_file).expect("read");
    assert!(on_disk.contains("\"metadata\""));
    assert!(on_disk.contains("\"styleAttributes\""));
    assert!(on_disk.contains("\"plecStage\": \"diagnose\""));
    assert!(on_disk.contains(&format!("\"plecObjectId\": \"{}\"", paper.id)));

    let stale = workspace.save_board("Pipeline".into(), nodes, document.edges, document.revision);
    assert!(matches!(stale, Err(PlecFailure::RevisionConflict { .. })));
    assert_eq!(
        workspace.get_object(paper.id).expect("get").boards[0].name,
        "Pipeline"
    );
}

#[test]
fn a_new_card_is_written_under_the_id_the_app_gave_it() {
    let (_directory, workspace) = open_vault();
    let id = "0d9b1a7e-3c2f-4e8a-9b6d-1f2e3a4b5c6d".to_owned();
    let created = workspace
        .create_object_with_id(id.clone(), paper_draft("Chosen id"))
        .expect("create");
    assert_eq!(created.id, id);
    let again = workspace.create_object_with_id(id, paper_draft("Second"));
    assert!(matches!(again, Err(PlecFailure::InvalidArgument { .. })));
}

#[test]
fn schema_and_helpers_are_exposed() {
    assert_eq!(core_version(), env!("CARGO_PKG_VERSION"));
    let paper_fields = field_specs(ObjectType::PAPER);
    let stance = paper_fields
        .iter()
        .find(|spec| spec.name == "stance")
        .expect("stance");
    assert_eq!(stance.kind, FieldKind::Choice);
    assert_eq!(
        stance.choices,
        vec!["supports", "contradicts", "neutral", "unknown"]
    );
    assert_eq!(stance.default_choice.as_deref(), Some("unknown"));
    assert_eq!(
        field_specs(ObjectType::DIRECTION)[0].kind,
        FieldKind::LongText
    );
    let idea_fields = field_specs(ObjectType::IDEA);
    let stage = idea_fields
        .iter()
        .find(|spec| spec.name == "pipeline_stage")
        .expect("pipeline stage");
    assert_eq!(stage.placement, FieldPlacement::WhenSet);
    assert_eq!(stance.placement, FieldPlacement::Property);
    assert_eq!(
        field_specs(ObjectType::DIRECTION)[0].placement,
        FieldPlacement::Body
    );
    assert_eq!(
        fold_into_body("Scope.".into(), "Open questions.".into()),
        "Scope.\n\nOpen questions."
    );
    assert_eq!(new_board_element_id().len(), 16);
    assert_ne!(new_board_element_id(), new_board_element_id());
}

#[derive(Default)]
struct ProgressRecorder {
    calls: Mutex<Vec<(u64, Option<u64>)>>,
}

impl PdfDownloadObserver for ProgressRecorder {
    fn progress_changed(&self, received: u64, total: Option<u64>) {
        self.calls.lock().expect("lock").push((received, total));
    }
}

fn text_field(detail: &plec_ffi::ObjectDetail, name: &str) -> Option<String> {
    detail
        .fields
        .iter()
        .find(|field| field.name == name)
        .and_then(|field| match &field.value {
            FieldValue::Text { value } => Some(value.clone()),
            _ => None,
        })
}

#[test]
fn a_pdf_is_attached_and_checked_through_the_binding() {
    let (_directory, workspace) = open_vault();
    let mut draft = paper_draft("Attention Is All You Need");
    draft.fields.push(Field {
        name: "arxiv_id".into(),
        value: FieldValue::Text {
            value: "1706.03762".into(),
        },
    });
    let paper = workspace.create_object(draft).expect("create");
    assert!(
        workspace
            .needs_pdf_download(paper.id.clone())
            .expect("needs")
    );

    let refused = workspace.attach_pdf(paper.id.clone(), "page.html".into(), b"<html>".to_vec());
    assert!(matches!(refused, Err(PlecFailure::InvalidArgument { .. })));

    let attached = workspace
        .attach_pdf(
            paper.id.clone(),
            "Attention.pdf".into(),
            b"%PDF-1.7 bound".to_vec(),
        )
        .expect("attach");
    assert_eq!(
        text_field(&attached, "pdf").as_deref(),
        Some("Attachments/Attention.pdf")
    );
    assert!(
        !workspace
            .needs_pdf_download(paper.id.clone())
            .expect("needs")
    );

    let recorder = Arc::new(ProgressRecorder::default());
    let kept = workspace
        .download_pdf(paper.id.clone(), Some(recorder.clone()))
        .expect("nothing to download");
    assert_eq!(
        text_field(&kept, "pdf").as_deref(),
        Some("Attachments/Attention.pdf")
    );
    assert!(recorder.calls.lock().expect("lock").is_empty());
    assert_eq!(
        fs::read(workspace.absolute_path("Attachments/Attention.pdf".into())).expect("file"),
        b"%PDF-1.7 bound"
    );
}
