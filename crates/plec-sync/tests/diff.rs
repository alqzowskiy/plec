use std::time::{Duration, Instant};

use plec_sync::diff::{apply_list, apply_text, utf16_offset};
use plec_sync::doc::new_doc;
use yrs::updates::decoder::Decode;
use yrs::{
    Any, Array, ArrayRef, Doc, GetString, Out, ReadTxn, StateVector, Text, TextRef, Transact,
    Update, WriteTxn,
};

const PAIRS: [(&str, &str); 12] = [
    ("hello world", "hello brave world"),
    ("hello world", "hello wrld!"),
    ("body", "Start: body"),
    ("body", "body, end"),
    ("everything goes", ""),
    ("", "from nothing"),
    ("Привет мир", "Привет, дивный новый мир"),
    ("你好世界", "你好，新的世界"),
    ("a👩‍💻b", "a👩‍💻👍🏽b"),
    ("👍🏽👨‍👩‍👧‍👦 family", "👨‍👩‍👧 family 👍"),
    ("line one\r\nline two\r\n", "line one\nline two\n"),
    ("mix: ab 中文 😀 кот\r\n", "mix: abc 中 😀😀 кит\n"),
];

fn body(doc: &Doc) -> TextRef {
    doc.get_or_insert_text("body")
}

fn text_doc(initial: &str) -> Doc {
    let doc = new_doc();
    let text = body(&doc);
    text.insert(&mut doc.transact_mut(), 0, initial);
    doc
}

fn copy_of(doc: &Doc) -> Doc {
    let copy = new_doc();
    let state = doc
        .transact()
        .encode_state_as_update_v1(&StateVector::default());
    copy.transact_mut()
        .apply_update(Update::decode_v1(&state).expect("decode"))
        .expect("apply");
    copy
}

fn exchange(first: &Doc, second: &Doc) {
    let first_vector = first.transact().state_vector();
    let second_vector = second.transact().state_vector();
    let to_second = first.transact().encode_diff_v1(&second_vector);
    let to_first = second.transact().encode_diff_v1(&first_vector);
    second
        .transact_mut()
        .apply_update(Update::decode_v1(&to_second).expect("decode"))
        .expect("apply");
    first
        .transact_mut()
        .apply_update(Update::decode_v1(&to_first).expect("decode"))
        .expect("apply");
}

fn edit_text(doc: &Doc, new: &str) {
    let text = body(doc);
    let mut txn = doc.transact_mut();
    let old = text.get_string(&txn);
    apply_text(&mut txn, &text, &old, new);
}

fn read_text(doc: &Doc) -> String {
    body(doc).get_string(&doc.transact())
}

fn list(doc: &Doc) -> ArrayRef {
    doc.get_or_insert_array("tags")
}

fn list_items(doc: &Doc) -> Vec<Any> {
    let array = list(doc);
    let txn = doc.transact();
    array
        .iter(&txn)
        .map(|value| match value {
            Out::Any(any) => any,
            other => panic!("unexpected {other:?}"),
        })
        .collect()
}

fn strings(items: &[&str]) -> Vec<Any> {
    items.iter().map(|item| Any::from(*item)).collect()
}

fn edit_list(doc: &Doc, new: &[Any]) {
    let old = list_items(doc);
    let array = list(doc);
    let mut txn = doc.transact_mut();
    apply_list(&mut txn, &array, &old, new);
}

#[test]
fn text_edits_reproduce_the_new_text_in_every_script() {
    for (old, new) in PAIRS {
        let doc = text_doc(old);
        edit_text(&doc, new);
        assert_eq!(read_text(&doc), new, "{old:?} -> {new:?}");
        assert_eq!(read_text(&copy_of(&doc)), new, "copy of {old:?} -> {new:?}");
    }
}

#[test]
fn every_pair_also_works_in_reverse() {
    for (new, old) in PAIRS {
        let doc = text_doc(old);
        edit_text(&doc, new);
        assert_eq!(read_text(&doc), new, "{old:?} -> {new:?}");
    }
}

#[test]
fn an_unchanged_text_produces_no_operations() {
    let doc = text_doc("same");
    let text = body(&doc);
    let mut txn = doc.transact_mut();
    apply_text(&mut txn, &text, "same", "same");
    assert!(!txn.has_changes());
}

#[test]
fn concurrent_edits_at_both_ends_keep_both() {
    let first = text_doc("Hello world");
    let second = copy_of(&first);
    edit_text(&first, "XHello world");
    edit_text(&second, "Hello worldY");
    exchange(&first, &second);
    assert_eq!(read_text(&first), "XHello worldY");
    assert_eq!(read_text(&second), "XHello worldY");
}

#[test]
fn concurrent_edits_around_emoji_and_cyrillic_converge() {
    let first = text_doc("Кот 👩‍💻 спит.\nВторая строка.\n");
    let second = copy_of(&first);
    edit_text(&first, "Кот 👩‍💻👍🏽 спит долго.\nВторая строка.\n");
    edit_text(&second, "Кот 👩‍💻 спит.\nВторая, новая строка 😀.\n");
    exchange(&first, &second);
    let merged = read_text(&first);
    assert_eq!(merged, read_text(&second));
    assert_eq!(merged, "Кот 👩‍💻👍🏽 спит долго.\nВторая, новая строка 😀.\n");
}

#[test]
fn concurrent_edits_in_different_paragraphs_of_a_long_note_are_both_kept() {
    let lines: Vec<String> = (0..300)
        .map(|index| format!("Paragraph {index}: текст 😀 with words.\r\n"))
        .collect();
    let original = lines.concat();
    let first = text_doc(&original);
    let second = copy_of(&first);
    let mut first_lines = lines.clone();
    first_lines[10] = "Paragraph 10: текст 😀 with more words.\r\n".to_owned();
    first_lines.insert(200, "A new paragraph from the first member.\n".to_owned());
    let mut second_lines = lines.clone();
    second_lines[150] = "Paragraph 150: changed by the second 👍🏽.\r\n".to_owned();
    second_lines.remove(250);
    edit_text(&first, &first_lines.concat());
    edit_text(&second, &second_lines.concat());
    exchange(&first, &second);
    let mut expected = lines;
    expected[10] = "Paragraph 10: текст 😀 with more words.\r\n".to_owned();
    expected[150] = "Paragraph 150: changed by the second 👍🏽.\r\n".to_owned();
    expected.remove(250);
    expected.insert(200, "A new paragraph from the first member.\n".to_owned());
    assert_eq!(read_text(&first), expected.concat());
    assert_eq!(read_text(&second), expected.concat());
}

#[test]
fn concurrent_list_inserts_are_kept_and_removals_apply() {
    let first = new_doc();
    edit_list(&first, &strings(&["a", "b", "c"]));
    let second = copy_of(&first);
    edit_list(&first, &strings(&["a", "x", "b", "c"]));
    edit_list(&second, &strings(&["a", "b", "y"]));
    exchange(&first, &second);
    let merged = list_items(&first);
    assert_eq!(merged, list_items(&second));
    assert_eq!(merged, strings(&["a", "x", "b", "y"]));
}

#[test]
fn list_edits_reproduce_the_new_list() {
    let cases: [(&[&str], &[&str]); 5] = [
        (&[], &["one"]),
        (&["one", "two"], &[]),
        (&["a", "b", "c", "d"], &["d", "c", "b", "a"]),
        (&["a", "a", "b"], &["a", "b", "b"]),
        (&["keep", "drop", "keep"], &["keep", "keep", "new"]),
    ];
    for (old, new) in cases {
        let doc = new_doc();
        edit_list(&doc, &strings(old));
        edit_list(&doc, &strings(new));
        assert_eq!(list_items(&doc), strings(new), "{old:?} -> {new:?}");
    }
    let doc = new_doc();
    let mixed = vec![Any::from(1), Any::Null, Any::from("x"), Any::Bool(true)];
    edit_list(&doc, &mixed);
    assert_eq!(list_items(&doc), mixed);
}

#[test]
fn utf16_offsets_count_surrogate_pairs() {
    assert_eq!(utf16_offset("a😀b", 0), 0);
    assert_eq!(utf16_offset("a😀b", 1), 1);
    assert_eq!(utf16_offset("a😀b", 2), 3);
    assert_eq!(utf16_offset("a😀b", 3), 4);
    assert_eq!(utf16_offset("a😀b", 10), 4);
    assert_eq!(utf16_offset("Привет", 3), 3);
}

#[test]
fn a_small_edit_in_a_large_body_is_fast() {
    let line = "Строка с текстом, emoji 😀 and ASCII words for a long note.\n";
    let old = line.repeat(2_000);
    let mut new = old.clone();
    new.insert_str(old.len() / 2, "inserted in the middle ");
    new.push_str("appended 👍🏽\n");
    let doc = text_doc(&old);
    let started = Instant::now();
    edit_text(&doc, &new);
    assert!(started.elapsed() < Duration::from_secs(5));
    assert_eq!(read_text(&doc), new);
}

#[test]
fn a_full_rewrite_of_a_large_body_still_ends_with_the_new_text() {
    let old: String = (0..20_000)
        .map(|index| char::from(b'a' + (index % 26) as u8))
        .collect();
    let new: String = (0..20_000)
        .map(|index| char::from(b'a' + ((index * 7 + 3) % 26) as u8))
        .collect();
    let doc = text_doc(&old);
    edit_text(&doc, &new);
    assert_eq!(read_text(&doc), new);
    let mut txn = doc.transact_mut();
    let root = txn.get_or_insert_text("body");
    assert_eq!(root.len(&txn), 20_000);
}
