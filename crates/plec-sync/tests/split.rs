use plec_core::board::{Canvas, CanvasNode};
use plec_sync::doc::{new_doc, read_board, write_board};
use plec_sync::split::{LARGEST_PUSH_BYTES, split_update};
use yrs::updates::decoder::Decode;
use yrs::{Any, Doc, GetString, Map, ReadTxn, StateVector, Text, Transact, Update, WriteTxn};

fn apply(doc: &Doc, bytes: &[u8]) {
    let update = Update::decode_v1(bytes).expect("decodes");
    doc.transact_mut().apply_update(update).expect("applies");
}

fn full_state(doc: &Doc) -> Vec<u8> {
    doc.transact()
        .encode_state_as_update_v1(&StateVector::default())
        .to_vec()
}

fn body(doc: &Doc) -> String {
    let txn = doc.transact();
    txn.get_text("body")
        .map(|text| text.get_string(&txn))
        .unwrap_or_default()
}

fn rebuilt(base: &[u8], pieces: &[Vec<u8>]) -> Doc {
    let peer = new_doc();
    apply(&peer, base);
    for piece in pieces {
        apply(&peer, piece);
    }
    peer
}

#[test]
fn a_small_update_is_left_alone() {
    let doc = new_doc();
    let update = {
        let mut txn = doc.transact_mut();
        let text = txn.get_or_insert_text("body");
        text.insert(&mut txn, 0, "Short.");
        txn.encode_update_v1()
    };
    assert_eq!(
        split_update(&update, LARGEST_PUSH_BYTES).expect("split"),
        vec![update]
    );
}

#[test]
fn a_large_text_update_is_split_without_breaking_characters() {
    let doc = new_doc();
    {
        let mut txn = doc.transact_mut();
        let text = txn.get_or_insert_text("body");
        text.insert(&mut txn, 0, "Start. Kept. Removed by the large change.\n");
    }
    let base = full_state(&doc);
    let large: String = (0..30_000)
        .map(|index| match index % 3 {
            0 => "😀".to_owned(),
            1 => format!("{index} текст "),
            _ => "𝄞🎉".to_owned(),
        })
        .collect();
    let update = {
        let mut txn = doc.transact_mut();
        let text = txn.get_or_insert_text("body");
        text.remove_range(&mut txn, 13, 28);
        text.insert(&mut txn, 7, &large);
        txn.encode_update_v1()
    };
    let limit = 16 * 1024;
    assert!(update.len() > 8 * limit);
    let pieces = split_update(&update, limit).expect("split");
    assert!(pieces.len() > 8, "{} pieces", pieces.len());
    assert!(pieces.iter().all(|piece| piece.len() <= limit));
    let peer = rebuilt(&base, &pieces);
    assert_eq!(body(&peer), body(&doc));
    assert!(!body(&peer).contains('\u{FFFD}'));
    assert!(body(&peer).starts_with("Start. 😀1 текст 𝄞🎉😀4 текст "));
    assert!(body(&peer).ends_with("𝄞🎉Kept. \n"));
}

#[test]
fn every_cut_inside_a_run_of_emoji_keeps_them_whole() {
    for limit in [4_001, 4_096, 5_003, 7_777] {
        let doc = new_doc();
        let base = full_state(&doc);
        let update = {
            let mut txn = doc.transact_mut();
            let text = txn.get_or_insert_text("body");
            text.insert(&mut txn, 0, &"😀".repeat(9_000));
            txn.encode_update_v1()
        };
        let pieces = split_update(&update, limit).expect("split");
        assert!(pieces.len() > 4);
        assert!(pieces.iter().all(|piece| piece.len() <= limit));
        assert_eq!(body(&rebuilt(&base, &pieces)), "😀".repeat(9_000));
    }
}

#[test]
fn a_large_board_update_is_split_by_element() {
    let doc = new_doc();
    let base = full_state(&doc);
    let canvas = Canvas {
        nodes: (0..4_000)
            .map(|index| {
                serde_json::from_value::<CanvasNode>(serde_json::json!({
                    "id": format!("node-{index}"),
                    "type": "text",
                    "text": format!("Card number {index} with some words on it"),
                    "x": index * 10,
                    "y": index * 5,
                    "width": 250,
                    "height": 60,
                }))
                .expect("node")
            })
            .collect(),
        ..Canvas::default()
    };
    let update = {
        let mut txn = doc.transact_mut();
        write_board(&mut txn, &doc, &canvas);
        txn.encode_update_v1()
    };
    let limit = 32 * 1024;
    assert!(update.len() > 4 * limit);
    let pieces = split_update(&update, limit).expect("split");
    assert!(pieces.iter().all(|piece| piece.len() <= limit));
    assert_eq!(read_board(&rebuilt(&base, &pieces)), Some(canvas));
}

#[test]
fn a_single_value_larger_than_the_limit_cannot_be_split() {
    let doc = new_doc();
    let update = {
        let mut txn = doc.transact_mut();
        let map = txn.get_or_insert_map("head");
        map.insert(&mut txn, "huge", Any::from("x".repeat(64 * 1024)));
        txn.encode_update_v1()
    };
    assert!(split_update(&update, 16 * 1024).is_err());
}
