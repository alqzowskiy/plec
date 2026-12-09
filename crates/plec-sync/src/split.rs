use yrs::updates::decoder::Decode;
use yrs::{IdSet, Update};

use crate::SyncError;

pub const LARGEST_PUSH_BYTES: usize = 256 * 1024;

const GC: u8 = 0;
const DELETED: u8 = 1;
const BINARY: u8 = 3;
const STRING: u8 = 4;
const EMBED: u8 = 5;
const FORMAT: u8 = 6;
const TYPE: u8 = 7;
const ANY: u8 = 8;
const SKIP: u8 = 10;
const HAS_ORIGIN: u8 = 0b1000_0000;
const HAS_RIGHT_ORIGIN: u8 = 0b0100_0000;
const HAS_PARENT_SUB: u8 = 0b0010_0000;
const CONTENT_BITS: u8 = 0b0001_1111;
const TYPE_XML_ELEMENT: u8 = 3;
const TYPE_XML_HOOK: u8 = 5;
const LONGEST_VARINT: usize = 10;
const RUN_HEADER_BYTES: usize = 3 * LONGEST_VARINT;
const PIECE_HEADER_BYTES: usize = 64;
const SMALLEST_PART_BYTES: usize = 256;

fn unsplittable(reason: impl std::fmt::Display) -> SyncError {
    SyncError::Document(format!("the update cannot be split: {reason}"))
}

fn write_var(out: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 {
        out.push((value as u8 & 0x7f) | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

struct Reader<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> Reader<'a> {
    fn byte(&mut self) -> Result<u8, SyncError> {
        let byte = *self
            .bytes
            .get(self.position)
            .ok_or_else(|| unsplittable("it ends early"))?;
        self.position += 1;
        Ok(byte)
    }

    fn var(&mut self) -> Result<u64, SyncError> {
        let mut value = 0u64;
        for shift in (0..LONGEST_VARINT as u32).map(|index| index * 7) {
            let byte = self.byte()?;
            value |= u64::from(byte & 0x7f).checked_shl(shift).unwrap_or(0);
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err(unsplittable("a number is too long"))
    }

    fn clock(&mut self) -> Result<u32, SyncError> {
        u32::try_from(self.var()?).map_err(|_| unsplittable("a clock is too large"))
    }

    fn skip_signed(&mut self) -> Result<(), SyncError> {
        for _ in 0..LONGEST_VARINT {
            if self.byte()? & 0x80 == 0 {
                return Ok(());
            }
        }
        Err(unsplittable("a number is too long"))
    }

    fn take(&mut self, length: usize) -> Result<&'a [u8], SyncError> {
        let end = self
            .position
            .checked_add(length)
            .filter(|end| *end <= self.bytes.len())
            .ok_or_else(|| unsplittable("it ends early"))?;
        let slice = &self.bytes[self.position..end];
        self.position = end;
        Ok(slice)
    }

    fn buffer(&mut self) -> Result<&'a [u8], SyncError> {
        let length =
            usize::try_from(self.var()?).map_err(|_| unsplittable("a length overflows"))?;
        self.take(length)
    }

    fn string(&mut self) -> Result<&'a str, SyncError> {
        std::str::from_utf8(self.buffer()?).map_err(|_| unsplittable("a string is not UTF-8"))
    }

    fn skip_any(&mut self) -> Result<(), SyncError> {
        match self.byte()? {
            120 | 121 | 126 | 127 => Ok(()),
            125 => self.skip_signed(),
            124 => self.take(4).map(|_| ()),
            122 | 123 => self.take(8).map(|_| ()),
            119 => self.string().map(|_| ()),
            118 => {
                for _ in 0..self.var()? {
                    self.string()?;
                    self.skip_any()?;
                }
                Ok(())
            }
            117 => {
                for _ in 0..self.var()? {
                    self.skip_any()?;
                }
                Ok(())
            }
            116 => self.buffer().map(|_| ()),
            other => Err(unsplittable(format!("unknown value type {other}"))),
        }
    }

    fn id(&mut self) -> Result<&'a [u8], SyncError> {
        let start = self.position;
        self.var()?;
        self.var()?;
        Ok(&self.bytes[start..self.position])
    }
}

#[derive(Clone)]
enum Content<'a> {
    Whole(&'a [u8]),
    Deleted(u32),
    Text(&'a str),
    Values(Vec<&'a [u8]>),
}

impl Content<'_> {
    fn write(&self, out: &mut Vec<u8>) {
        match self {
            Content::Whole(bytes) => out.extend_from_slice(bytes),
            Content::Deleted(length) => write_var(out, u64::from(*length)),
            Content::Text(text) => {
                write_var(out, text.len() as u64);
                out.extend_from_slice(text.as_bytes());
            }
            Content::Values(values) => {
                write_var(out, values.len() as u64);
                for value in values {
                    out.extend_from_slice(value);
                }
            }
        }
    }
}

#[derive(Clone)]
struct Item<'a> {
    info: u8,
    origin: Vec<u8>,
    right: &'a [u8],
    parent: &'a [u8],
    content: Content<'a>,
}

impl<'a> Item<'a> {
    fn encode(&self) -> Vec<u8> {
        let mut out = vec![self.info];
        out.extend_from_slice(&self.origin);
        out.extend_from_slice(self.right);
        out.extend_from_slice(self.parent);
        self.content.write(&mut out);
        out
    }

    fn overhead(&self) -> usize {
        1 + self.origin.len() + self.right.len() + self.parent.len() + LONGEST_VARINT
    }

    fn cut_for(&self, room: usize) -> Option<(Content<'a>, Content<'a>, u32)> {
        let available = room.checked_sub(self.overhead())?;
        if available < SMALLEST_PART_BYTES {
            return None;
        }
        match &self.content {
            Content::Text(text) => {
                let mut bytes = 0usize;
                let mut units = 0u32;
                for character in text.chars() {
                    if bytes + character.len_utf8() > available {
                        break;
                    }
                    bytes += character.len_utf8();
                    units += character.len_utf16() as u32;
                }
                (bytes > 0 && bytes < text.len()).then(|| {
                    (
                        Content::Text(&text[..bytes]),
                        Content::Text(&text[bytes..]),
                        units,
                    )
                })
            }
            Content::Values(values) => {
                let mut bytes = 0usize;
                let mut count = 0usize;
                for value in values {
                    if bytes + value.len() > available {
                        break;
                    }
                    bytes += value.len();
                    count += 1;
                }
                (count > 0 && count < values.len()).then(|| {
                    (
                        Content::Values(values[..count].to_vec()),
                        Content::Values(values[count..].to_vec()),
                        count as u32,
                    )
                })
            }
            Content::Whole(_) | Content::Deleted(_) => None,
        }
    }

    fn split(&self, client: u64, clock: u32, room: usize) -> Option<(Vec<u8>, Item<'a>, u32)> {
        let (left, right, length) = self.cut_for(room)?;
        let head = Item {
            content: left,
            ..self.clone()
        };
        let mut origin = Vec::new();
        write_var(&mut origin, client);
        write_var(&mut origin, u64::from(clock + length - 1));
        let tail = Item {
            info: (self.info & (CONTENT_BITS | HAS_RIGHT_ORIGIN | HAS_PARENT_SUB)) | HAS_ORIGIN,
            origin,
            right: self.right,
            parent: &[],
            content: right,
        };
        Some((head.encode(), tail, length))
    }
}

enum Block<'a> {
    Raw(&'a [u8]),
    Item(Item<'a>),
}

struct Run<'a> {
    client: u64,
    clock: u32,
    blocks: Vec<(u32, Block<'a>)>,
}

fn read_item<'a>(reader: &mut Reader<'a>, info: u8) -> Result<(u32, Item<'a>), SyncError> {
    let origin = if info & HAS_ORIGIN != 0 {
        reader.id()?.to_vec()
    } else {
        Vec::new()
    };
    let right = if info & HAS_RIGHT_ORIGIN != 0 {
        reader.id()?
    } else {
        &[]
    };
    let parent_start = reader.position;
    if info & (HAS_ORIGIN | HAS_RIGHT_ORIGIN) == 0 {
        if reader.var()? == 1 {
            reader.string()?;
        } else {
            reader.id()?;
        }
        if info & HAS_PARENT_SUB != 0 {
            reader.string()?;
        }
    }
    let parent = &reader.bytes[parent_start..reader.position];
    let content_start = reader.position;
    let (length, content) = match info & CONTENT_BITS {
        DELETED => {
            let length = reader.clock()?;
            (length, Content::Deleted(length))
        }
        STRING => {
            let text = reader.string()?;
            let units = text.encode_utf16().count();
            let units = u32::try_from(units).map_err(|_| unsplittable("a string is too long"))?;
            (units, Content::Text(text))
        }
        ANY => {
            let count = reader.var()?;
            let mut values = Vec::new();
            for _ in 0..count {
                let start = reader.position;
                reader.skip_any()?;
                values.push(&reader.bytes[start..reader.position]);
            }
            let count = u32::try_from(values.len()).map_err(|_| unsplittable("too many values"))?;
            (count, Content::Values(values))
        }
        BINARY => {
            reader.buffer()?;
            (
                1,
                Content::Whole(&reader.bytes[content_start..reader.position]),
            )
        }
        EMBED => {
            reader.string()?;
            (
                1,
                Content::Whole(&reader.bytes[content_start..reader.position]),
            )
        }
        FORMAT => {
            reader.string()?;
            reader.string()?;
            (
                1,
                Content::Whole(&reader.bytes[content_start..reader.position]),
            )
        }
        TYPE => {
            let type_ref = reader.byte()?;
            if type_ref == TYPE_XML_ELEMENT || type_ref == TYPE_XML_HOOK {
                reader.string()?;
            } else if type_ref > 6 {
                return Err(unsplittable(format!("type {type_ref} is not supported")));
            }
            (
                1,
                Content::Whole(&reader.bytes[content_start..reader.position]),
            )
        }
        other => return Err(unsplittable(format!("content {other} is not supported"))),
    };
    if length == 0 {
        return Err(unsplittable("an item is empty"));
    }
    Ok((
        length,
        Item {
            info,
            origin,
            right,
            parent,
            content,
        },
    ))
}

fn read_runs(update: &[u8]) -> Result<(Vec<Run<'_>>, &[u8]), SyncError> {
    let mut reader = Reader {
        bytes: update,
        position: 0,
    };
    let mut runs = Vec::new();
    for _ in 0..reader.var()? {
        let count = reader.var()?;
        let client = reader.var()?;
        let clock = reader.clock()?;
        let mut blocks = Vec::new();
        for _ in 0..count {
            let start = reader.position;
            let info = reader.byte()?;
            match info {
                GC | SKIP => {
                    let length = reader.clock()?;
                    blocks.push((length, Block::Raw(&update[start..reader.position])));
                }
                info => {
                    let (length, item) = read_item(&mut reader, info)?;
                    blocks.push((length, Block::Item(item)));
                }
            }
        }
        runs.push(Run {
            client,
            clock,
            blocks,
        });
    }
    Ok((runs, &update[reader.position..]))
}

#[derive(Default)]
struct Pieces {
    done: Vec<Vec<u8>>,
    runs: Vec<(u64, u32, u32, u64, Vec<u8>)>,
    size: usize,
}

impl Pieces {
    fn is_empty(&self) -> bool {
        self.runs.is_empty()
    }

    fn room(&self, budget: usize, client: u64, clock: u32) -> usize {
        let header = if self.continues(client, clock) {
            0
        } else {
            RUN_HEADER_BYTES
        };
        budget.saturating_sub(self.size + header)
    }

    fn continues(&self, client: u64, clock: u32) -> bool {
        self.runs
            .last()
            .is_some_and(|(known, start, length, _, _)| *known == client && start + length == clock)
    }

    fn add(&mut self, client: u64, clock: u32, length: u32, encoded: &[u8]) {
        if !self.continues(client, clock) {
            self.runs.push((client, clock, 0, 0, Vec::new()));
            self.size += RUN_HEADER_BYTES;
        }
        if let Some(run) = self.runs.last_mut() {
            run.2 += length;
            run.3 += 1;
            run.4.extend_from_slice(encoded);
        }
        self.size += encoded.len();
    }

    fn encode(&mut self, deletions: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        write_var(&mut out, self.runs.len() as u64);
        for (client, clock, _, count, bytes) in self.runs.drain(..) {
            write_var(&mut out, count);
            write_var(&mut out, client);
            write_var(&mut out, u64::from(clock));
            out.extend_from_slice(&bytes);
        }
        out.extend_from_slice(deletions);
        self.size = 0;
        out
    }

    fn flush(&mut self) {
        if !self.is_empty() {
            let piece = self.encode(&[0]);
            self.done.push(piece);
        }
    }
}

fn insertions(update: &[u8]) -> Result<IdSet, SyncError> {
    Update::decode_v1(update)
        .map(|decoded| decoded.insertions(true))
        .map_err(unsplittable)
}

pub fn split_update(update: &[u8], limit: usize) -> Result<Vec<Vec<u8>>, SyncError> {
    if update.len() <= limit {
        return Ok(vec![update.to_vec()]);
    }
    let budget = limit
        .checked_sub(PIECE_HEADER_BYTES)
        .filter(|budget| *budget > SMALLEST_PART_BYTES + RUN_HEADER_BYTES)
        .ok_or_else(|| unsplittable("the limit is too small"))?;
    let (runs, deletions) = read_runs(update)?;
    let mut pieces = Pieces::default();
    for run in runs {
        let mut clock = run.clock;
        for (length, block) in run.blocks {
            let mut length = length;
            let mut current = block;
            loop {
                let encoded = match &current {
                    Block::Raw(bytes) => bytes.to_vec(),
                    Block::Item(item) => item.encode(),
                };
                let room = pieces.room(budget, run.client, clock);
                if encoded.len() <= room {
                    pieces.add(run.client, clock, length, &encoded);
                    clock += length;
                    break;
                }
                let split = match &current {
                    Block::Item(item) => item.split(run.client, clock, room),
                    Block::Raw(_) => None,
                };
                if let Some((head, tail, head_length)) = split {
                    pieces.add(run.client, clock, head_length, &head);
                    pieces.flush();
                    clock += head_length;
                    length -= head_length;
                    current = Block::Item(tail);
                    continue;
                }
                if pieces.is_empty() {
                    return Err(unsplittable(format!(
                        "one change takes {} bytes",
                        encoded.len()
                    )));
                }
                pieces.flush();
            }
        }
    }
    if pieces.size + deletions.len() > budget {
        pieces.flush();
    }
    let last = pieces.encode(deletions);
    pieces.done.push(last);
    let wanted = insertions(update)?;
    let mut covered = IdSet::new();
    for piece in &pieces.done {
        if piece.len() > limit {
            return Err(unsplittable("a piece is still too large"));
        }
        covered.merge_with(insertions(piece)?);
    }
    if !wanted.diff(&covered).is_empty() {
        return Err(unsplittable("the pieces lose part of the update"));
    }
    Ok(pieces.done)
}
