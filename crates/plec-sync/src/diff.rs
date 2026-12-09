use std::ops::Range;
use std::time::Duration;

use similar::{Algorithm, DiffTag, TextDiff, capture_diff_slices};
use yrs::{Any, Array, ArrayRef, Text, TextRef, TransactionMut};

const TEXT_DIFF_TIMEOUT: Duration = Duration::from_millis(500);
const LINE_MODE_BYTES: usize = 4_000;

pub fn apply_text(txn: &mut TransactionMut, text: &TextRef, old: &str, new: &str) {
    if old == new {
        return;
    }
    let prefix_bytes: usize = old
        .chars()
        .zip(new.chars())
        .take_while(|(first, second)| first == second)
        .map(|(character, _)| character.len_utf8())
        .sum();
    let old_rest = &old[prefix_bytes..];
    let new_rest = &new[prefix_bytes..];
    let suffix_bytes: usize = old_rest
        .chars()
        .rev()
        .zip(new_rest.chars().rev())
        .take_while(|(first, second)| first == second)
        .map(|(character, _)| character.len_utf8())
        .sum();
    let old_middle = &old_rest[..old_rest.len() - suffix_bytes];
    let new_middle = &new_rest[..new_rest.len() - suffix_bytes];
    let base = utf16_length(&old[..prefix_bytes]);
    let spans_lines = old_middle.contains('\n') || new_middle.contains('\n');
    if spans_lines && old_middle.len() + new_middle.len() > LINE_MODE_BYTES {
        apply_lines(txn, text, base, old_middle, new_middle);
    } else {
        apply_chars(txn, text, base, old_middle, new_middle);
    }
}

fn apply_lines(txn: &mut TransactionMut, text: &TextRef, base: u32, old: &str, new: &str) {
    let diff = TextDiff::configure()
        .algorithm(Algorithm::Myers)
        .timeout(TEXT_DIFF_TIMEOUT)
        .diff_lines(old, new);
    let old_lines: Vec<&str> = diff.iter_old_slices().collect();
    let new_lines: Vec<&str> = diff.iter_new_slices().collect();
    let mut line_starts = Vec::with_capacity(old_lines.len() + 1);
    let mut offset = base;
    line_starts.push(offset);
    for line in &old_lines {
        offset += utf16_length(line);
        line_starts.push(offset);
    }
    for op in diff.ops().iter().rev() {
        let (tag, old_range, new_range) = op.as_tag_tuple();
        if tag == DiffTag::Equal {
            continue;
        }
        let start = line_starts[old_range.start];
        let old_segment = old_lines[old_range].concat();
        let new_segment = new_lines[new_range].concat();
        apply_chars(txn, text, start, &old_segment, &new_segment);
    }
}

fn apply_chars(txn: &mut TransactionMut, text: &TextRef, base: u32, old: &str, new: &str) {
    let diff = TextDiff::configure()
        .algorithm(Algorithm::Myers)
        .timeout(TEXT_DIFF_TIMEOUT)
        .diff_chars(old, new);
    let offsets = utf16_prefix(old);
    let new_chars: Vec<char> = new.chars().collect();
    for op in diff.ops().iter().rev() {
        let (tag, old_range, new_range) = op.as_tag_tuple();
        if tag == DiffTag::Equal {
            continue;
        }
        let start = base + offsets[old_range.start];
        let end = base + offsets[old_range.end];
        if end > start {
            text.remove_range(txn, start, end - start);
        }
        if !new_range.is_empty() {
            let inserted: String = new_chars[new_range].iter().collect();
            text.insert(txn, start, &inserted);
        }
    }
}

pub fn apply_list(txn: &mut TransactionMut, array: &ArrayRef, old: &[Any], new: &[Any]) {
    for (old_range, new_range) in list_changes(old, new) {
        let length = (old_range.end - old_range.start) as u32;
        if length > 0 {
            array.remove_range(txn, old_range.start as u32, length);
        }
        if !new_range.is_empty() {
            array.insert_range(txn, old_range.start as u32, new[new_range].iter().cloned());
        }
    }
}

fn utf16_length(text: &str) -> u32 {
    text.chars()
        .map(|character| character.len_utf16() as u32)
        .sum()
}

pub fn utf16_offset(text: &str, char_index: usize) -> u32 {
    text.chars()
        .take(char_index)
        .map(|character| character.len_utf16() as u32)
        .sum()
}

pub(crate) fn list_changes<T: PartialEq>(
    old: &[T],
    new: &[T],
) -> Vec<(Range<usize>, Range<usize>)> {
    if old == new {
        return Vec::new();
    }
    let mut distinct: Vec<&T> = Vec::new();
    let old_keys: Vec<usize> = old.iter().map(|item| intern(&mut distinct, item)).collect();
    let new_keys: Vec<usize> = new.iter().map(|item| intern(&mut distinct, item)).collect();
    capture_diff_slices(Algorithm::Myers, &old_keys, &new_keys)
        .into_iter()
        .rev()
        .filter_map(|op| {
            let (tag, old_range, new_range) = op.as_tag_tuple();
            (tag != DiffTag::Equal).then_some((old_range, new_range))
        })
        .collect()
}

fn intern<'a, T: PartialEq>(distinct: &mut Vec<&'a T>, item: &'a T) -> usize {
    match distinct.iter().position(|known| *known == item) {
        Some(position) => position,
        None => {
            distinct.push(item);
            distinct.len() - 1
        }
    }
}

fn utf16_prefix(text: &str) -> Vec<u32> {
    let mut offsets = Vec::with_capacity(text.len() + 1);
    let mut offset = 0u32;
    offsets.push(offset);
    for character in text.chars() {
        offset += character.len_utf16() as u32;
        offsets.push(offset);
    }
    offsets
}
