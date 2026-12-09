use std::fs;
use std::path::{Path, PathBuf};

use plec_core::board::{Canvas, parse_canvas, render_canvas};
use plec_core::frontmatter::{parse_object, render_object};
use plec_core::vault::{VaultFileKind, classify, stem_of};
use plec_core::{Language, ObjectDocument, Workspace};
use plec_sync::doc::{
    AttachmentEntry, DocKind, SPACE_DOC, SpaceEntry, attachments, board_doc_id, board_entries,
    board_id_for_path, canonical_doc_id, is_valid_doc_id, new_doc, object_doc_id, object_entries,
    object_key, parse_doc_id, read_board, read_object, set_attachment, set_board_entry,
    set_object_entry, write_board, write_object,
};
use yrs::updates::decoder::Decode;
use yrs::{Doc, ReadTxn, StateVector, Transact, Update};

const RICH_OBJECT: &str = "---\nid: 0b0f3a52-5a43-4a43-9d0c-6f1f8f1d2a11\ntype: paper\ntitle: 'Mode collapse: a survey'\nauthors:\n- Ada Lovelace\n- Иван Петров\nyear: 2023\narxiv_id: '2301.10000'\nabstract: |-\n  First line: with colon\n  Second line with \"quotes\" and # hash\nvenue: 'yes'\nstance: supports\nstatus: reading\ntags:\n- diversity\n- обзор\nrelations:\n- type: builds_on\n  target_id: 6d1c8b9e-0f55-4f0a-8a51-0a7f4b2f9c00\n- type: supports\n  target_id: 9a9a9a9a-0f55-4f0a-8a51-0a7f4b2f9c00\ncreated: 2026-12-06T10:00:00Z\nupdated: 2026-12-06T11:30:00Z\nzeta: 1\ncssclasses: wide\nalpha:\n- 1\n- two\n- nested:\n    deep: true\n    list: [3.5, null]\n---\n\n# Notes\r\n\r\nSee [[Mode Collapse]] and $x^2$ 👩‍💻.\n";

const OBSIDIAN_CANVAS: &str = r##"{
	"nodes":[
		{"id":"a1","type":"text","text":"Hello","x":-120,"y":-40.6,"width":250,"height":60,"color":"3"},
		{"id":"b2","type":"file","file":"Papers/Mode Collapse.md","x":200,"y":0,"width":400,"height":400,"subpath":"#Notes"},
		{"id":"c3","type":"link","url":"https://arxiv.org","x":0,"y":500,"width":300,"height":200},
		{"id":"g4","type":"group","label":"Stage","x":-200,"y":-100,"width":900,"height":900,"background":"Attachments/bg.png","backgroundStyle":"cover","styleAttributes":{"shape":"pill","border":"dashed"}}
	],
	"edges":[
		{"id":"e1","fromNode":"a1","fromSide":"right","toNode":"b2","toSide":"left","toEnd":"arrow","label":"leads to","color":"#ff0000"},
		{"id":"e0","fromNode":"c3","toNode":"g4","plecWeight":0.25}
	],
	"metadata":{"version":"1.0-1.0","frontmatter":{}}
}"##;

fn seeded_space(language: Language) -> (tempfile::TempDir, PathBuf) {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Space");
    Workspace::open_with_starter_data(&root, language, true).expect("seeded space");
    (directory, root)
}

fn files_under(root: &Path, folder: &str) -> Vec<(String, String)> {
    let mut found = Vec::new();
    let mut pending = vec![root.join(folder)];
    while let Some(directory) = pending.pop() {
        let Ok(entries) = fs::read_dir(&directory) else {
            continue;
        };
        for entry in entries.filter_map(Result::ok) {
            let path = entry.path();
            if path.is_dir() {
                pending.push(path);
            } else if let Ok(text) = fs::read_to_string(&path) {
                let relative = path
                    .strip_prefix(root)
                    .expect("inside root")
                    .components()
                    .map(|component| component.as_os_str().to_string_lossy().into_owned())
                    .collect::<Vec<_>>()
                    .join("/");
                found.push((relative, text));
            }
        }
    }
    found.sort();
    found
}

fn object_texts(root: &Path) -> Vec<(String, String)> {
    ["Papers", "Concepts", "Ideas", "Directions"]
        .iter()
        .flat_map(|folder| files_under(root, folder))
        .filter(|(relative, _)| matches!(classify(relative), Some(VaultFileKind::Object(_))))
        .collect()
}

fn parse(relative: &str, text: &str) -> ObjectDocument {
    let Some(VaultFileKind::Object(object_type)) = classify(relative) else {
        panic!("{relative} is not an object path");
    };
    parse_object(text, object_type, stem_of(relative))
        .expect("parse")
        .document
}

fn written(object: &ObjectDocument) -> Doc {
    let doc = new_doc();
    {
        let mut txn = doc.transact_mut();
        write_object(&mut txn, &doc, object);
    }
    doc
}

fn written_board(canvas: &Canvas) -> Doc {
    let doc = new_doc();
    {
        let mut txn = doc.transact_mut();
        write_board(&mut txn, &doc, canvas);
    }
    doc
}

fn copied(doc: &Doc) -> Doc {
    let state = doc
        .transact()
        .encode_state_as_update_v1(&StateVector::default());
    let copy = new_doc();
    copy.transact_mut()
        .apply_update(Update::decode_v1(&state).expect("decode"))
        .expect("apply");
    copy
}

fn assert_object_round_trip(relative: &str, text: &str) {
    let object = parse(relative, text);
    let expected = render_object(&object).expect("render");
    let doc = written(&object);
    let read = read_object(&doc).expect("object reads back");
    assert_eq!(
        render_object(&read).expect("render"),
        expected,
        "{relative}"
    );
    let remote = read_object(&copied(&doc)).expect("object reads back after encoding");
    assert_eq!(
        render_object(&remote).expect("render"),
        expected,
        "{relative} after encoding"
    );
}

fn assert_board_round_trip(name: &str, text: &str) {
    let canvas = parse_canvas(text).expect("parse canvas");
    let expected = render_canvas(&canvas).expect("render");
    let doc = written_board(&canvas);
    let read = read_board(&doc).expect("board reads back");
    assert_eq!(render_canvas(&read).expect("render"), expected, "{name}");
    let remote = read_board(&copied(&doc)).expect("board reads back after encoding");
    assert_eq!(
        render_canvas(&remote).expect("render"),
        expected,
        "{name} after encoding"
    );
}

#[test]
fn fixture_and_seed_objects_round_trip_through_documents() {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("../plec-core/tests/fixtures");
    for (relative, text) in files_under(&fixtures, ".") {
        if relative.ends_with(".md") {
            assert_object_round_trip(&format!("Papers/{}", stem_of(&relative)), &text);
        }
    }
    for language in [Language::English, Language::Russian] {
        let (_directory, root) = seeded_space(language);
        let objects = object_texts(&root);
        assert_eq!(objects.len(), 8);
        for (relative, text) in objects {
            assert_object_round_trip(&relative, &text);
        }
    }
}

#[test]
fn a_rich_object_with_unknown_keys_round_trips() {
    assert_object_round_trip("Papers/Mode collapse a survey.md", RICH_OBJECT);
    let object = parse("Papers/Mode collapse a survey.md", RICH_OBJECT);
    let read = read_object(&written(&object)).expect("read");
    assert_eq!(read, object);
}

#[test]
fn seed_boards_and_an_obsidian_board_round_trip_through_documents() {
    for language in [Language::English, Language::Russian] {
        let (_directory, root) = seeded_space(language);
        let boards = files_under(&root, "Boards");
        assert_eq!(boards.len(), 2);
        for (relative, text) in boards {
            assert_board_round_trip(&relative, &text);
        }
    }
    assert_board_round_trip("obsidian", OBSIDIAN_CANVAS);
}

#[test]
fn writing_a_second_version_replaces_the_first() {
    let first = parse("Papers/Mode collapse a survey.md", RICH_OBJECT);
    let mut second = first.clone();
    second.title = "Another title".to_owned();
    second.tags = vec!["single".to_owned()];
    second.relations.truncate(1);
    second.fields.remove("authors");
    second.fields.insert(
        "year".to_owned(),
        plec_core::FieldValue::Integer(2_000_000_000_000),
    );
    second.extra.shift_remove("zeta");
    second.body = "Short body\n".to_owned();
    let doc = written(&first);
    {
        let mut txn = doc.transact_mut();
        write_object(&mut txn, &doc, &second);
    }
    assert_eq!(read_object(&doc).expect("read"), second);
    assert_eq!(read_object(&copied(&doc)).expect("read copy"), second);

    let canvas_a = parse_canvas(OBSIDIAN_CANVAS).expect("canvas");
    let mut canvas_b = canvas_a.clone();
    canvas_b.nodes.remove(0);
    canvas_b.nodes[0].x = 999;
    canvas_b.edges.clear();
    canvas_b.extra.clear();
    let board = written_board(&canvas_a);
    {
        let mut txn = board.transact_mut();
        write_board(&mut txn, &board, &canvas_b);
    }
    assert_eq!(read_board(&board).expect("read board"), canvas_b);
}

#[test]
fn rewriting_the_same_object_changes_nothing() {
    let object = parse("Papers/Mode collapse a survey.md", RICH_OBJECT);
    let doc = written(&object);
    let mut txn = doc.transact_mut();
    write_object(&mut txn, &doc, &object);
    assert!(!txn.has_changes());
    drop(txn);
    let canvas = parse_canvas(OBSIDIAN_CANVAS).expect("canvas");
    let board = written_board(&canvas);
    let mut txn = board.transact_mut();
    write_board(&mut txn, &board, &canvas);
    assert!(!txn.has_changes());
}

#[test]
fn an_empty_document_reads_as_nothing() {
    assert_eq!(read_object(&new_doc()), None);
    assert_eq!(read_board(&new_doc()), None);
}

#[test]
fn document_ids_are_parsed() {
    assert_eq!(parse_doc_id(SPACE_DOC), Some(DocKind::Space));
    assert_eq!(
        parse_doc_id("o:123"),
        Some(DocKind::Object("123".to_owned()))
    );
    assert_eq!(
        parse_doc_id("b:Boards/Hypothesis"),
        Some(DocKind::Board("Boards/Hypothesis".to_owned()))
    );
    assert_eq!(parse_doc_id("x:1"), None);
    assert_eq!(parse_doc_id("o:"), None);
    assert_eq!(parse_doc_id("spaces"), None);
    assert_eq!(
        object_doc_id("5b0c8c8e-1111-4a43-9d0c-6f1f8f1d2a11"),
        "o:5b0c8c8e-1111-4a43-9d0c-6f1f8f1d2a11"
    );
    assert_eq!(board_doc_id("Boards/Hypothesis"), "b:Boards/Hypothesis");
}

#[test]
fn object_ids_that_are_not_uuids_get_a_stable_uuid_document() {
    assert_eq!(object_key("123"), "4cb952cc-635c-52cf-b8e6-570b30f1744a");
    assert_eq!(
        object_doc_id("123"),
        "o:4cb952cc-635c-52cf-b8e6-570b30f1744a"
    );
    assert_eq!(
        object_doc_id("202312101530"),
        "o:61a80f70-fa50-58b1-9c05-1f43a12f687f"
    );
    assert_eq!(canonical_doc_id("o:123"), object_doc_id("123"));
    assert_eq!(canonical_doc_id("space"), "space");
    assert!(is_valid_doc_id(&object_doc_id("123")));
    assert!(is_valid_doc_id("o:5B0C8C8E-1111-4A43-9D0C-6F1F8F1D2A11"));
    assert!(!is_valid_doc_id("o:123"));
    assert!(!is_valid_doc_id(&format!("b:{}", "x".repeat(600))));
    assert!(!is_valid_doc_id("x:1"));
    assert!(is_valid_doc_id("b:Boards/Hypothesis"));
    assert!(is_valid_doc_id(SPACE_DOC));
}

#[test]
fn board_ids_come_from_paths() {
    assert_eq!(
        board_id_for_path("Boards\\Hypothesis.canvas"),
        "Boards/Hypothesis"
    );
    assert_eq!(
        board_id_for_path("Boards/Sub/Plan.CANVAS"),
        "Boards/Sub/Plan"
    );
    assert_eq!(board_id_for_path("Boards/v1.2.canvas"), "Boards/v1.2");
}

#[test]
fn the_space_index_keeps_objects_boards_and_attachments() {
    let doc = new_doc();
    {
        let mut txn = doc.transact_mut();
        set_object_entry(
            &mut txn,
            &doc,
            "id-2",
            &SpaceEntry {
                path: "Ideas/B.md".to_owned(),
                kind: "idea".to_owned(),
                trashed: false,
            },
        );
        set_object_entry(
            &mut txn,
            &doc,
            "id-1",
            &SpaceEntry {
                path: "Papers/A.md".to_owned(),
                kind: "paper".to_owned(),
                trashed: true,
            },
        );
        set_board_entry(
            &mut txn,
            &doc,
            "Boards/Plan",
            &SpaceEntry {
                path: "Boards/Renamed.canvas".to_owned(),
                kind: "board".to_owned(),
                trashed: false,
            },
        );
        set_attachment(
            &mut txn,
            &doc,
            "Attachments/a.pdf",
            &AttachmentEntry {
                sha256: "ab".repeat(32),
                size: 5_000_000_000,
            },
        );
    }
    {
        let mut txn = doc.transact_mut();
        set_object_entry(
            &mut txn,
            &doc,
            "id-2",
            &SpaceEntry {
                path: "Ideas/B 2.md".to_owned(),
                kind: "idea".to_owned(),
                trashed: false,
            },
        );
    }
    for doc in [doc.clone(), copied(&doc)] {
        assert_eq!(
            object_entries(&doc),
            vec![
                (
                    "id-1".to_owned(),
                    SpaceEntry {
                        path: "Papers/A.md".to_owned(),
                        kind: "paper".to_owned(),
                        trashed: true,
                    }
                ),
                (
                    "id-2".to_owned(),
                    SpaceEntry {
                        path: "Ideas/B 2.md".to_owned(),
                        kind: "idea".to_owned(),
                        trashed: false,
                    }
                ),
            ]
        );
        assert_eq!(
            board_entries(&doc),
            vec![(
                "Boards/Plan".to_owned(),
                SpaceEntry {
                    path: "Boards/Renamed.canvas".to_owned(),
                    kind: "board".to_owned(),
                    trashed: false,
                }
            )]
        );
        assert_eq!(
            attachments(&doc),
            vec![(
                "Attachments/a.pdf".to_owned(),
                AttachmentEntry {
                    sha256: "ab".repeat(32),
                    size: 5_000_000_000,
                }
            )]
        );
    }
}
