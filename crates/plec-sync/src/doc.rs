use std::collections::{BTreeMap, HashSet};

use plec_core::board::{Canvas, CanvasEdge, CanvasNode};
use plec_core::schema::{apply_defaults, field_spec, lenient_value, value_to_yaml};
use plec_core::{
    FieldMap, FieldValue, ObjectDocument, ObjectType, Relation, RelationType, SpaceDescription,
};
use serde_json::{Map as JsonMap, Value as JsonValue};
use serde_yaml::{Mapping, Value as YamlValue};
use sha1::{Digest, Sha1};
use yrs::{
    Any, Array, ArrayPrelim, ArrayRef, Doc, GetString, Map, MapPrelim, MapRef, Number, OffsetKind,
    Options, Out, ReadTxn, TextRef, Transact, TransactionMut, WriteTxn,
};

use crate::diff::{apply_list, apply_text, list_changes};
use crate::store::hex;

pub const SPACE_DOC: &str = "space";

const OBJECT_PREFIX: &str = "o:";
const BOARD_PREFIX: &str = "b:";
const BOARD_SUFFIX: &str = ".canvas";

const HEAD: &str = "head";
const FIELDS: &str = "fields";
const TAGS: &str = "tags";
const RELATIONS: &str = "relations";
const EXTRA: &str = "extra";
const EXTRA_ORDER: &str = "extra_order";
const BODY: &str = "body";

const NODES: &str = "nodes";
const EDGES: &str = "edges";
const META: &str = "meta";
const NODE_ORDER: &str = "node_order";
const EDGE_ORDER: &str = "edge_order";

const OBJECTS: &str = "objects";
const BOARDS: &str = "boards";
const ATTACHMENTS: &str = "attachments";

const KEY_ID: &str = "id";
const KEY_TITLE: &str = "title";
const KEY_TYPE: &str = "type";
const KEY_CREATED: &str = "created";
const KEY_UPDATED: &str = "updated";
const KEY_TARGET: &str = "target";
const KEY_PATH: &str = "path";
const KEY_TRASHED: &str = "trashed";
const KEY_SHA256: &str = "sha256";
const KEY_SIZE: &str = "size";
const KEY_NAME: &str = "name";
const KEY_SPACE_FILE: &str = "space_yaml";
const BOARD_KIND: &str = "board";
const LARGEST_DOC_ID_BYTES: usize = 512;
const URL_NAMESPACE: [u8; 16] = [
    0x6b, 0xa7, 0xb8, 0x11, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8,
];
const OBJECT_KEY_PREFIX: &str = "https://plec.dev/objects/";
const LARGEST_EXACT_FLOAT_INTEGER: f64 = 9_007_199_254_740_991.0;
const SMALLEST_ENCODED_FLOAT_INTEGER: f64 = 2_147_483_648.0;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DocKind {
    Space,
    Object(String),
    Board(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpaceEntry {
    pub path: String,
    pub kind: String,
    pub trashed: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AttachmentEntry {
    pub sha256: String,
    pub size: u64,
}

pub fn new_doc() -> Doc {
    Doc::with_options(Options {
        offset_kind: OffsetKind::Utf16,
        ..Options::default()
    })
}

pub fn is_uuid(text: &str) -> bool {
    let groups: Vec<&str> = text.split('-').collect();
    groups.len() == 5
        && groups.iter().zip([8, 4, 4, 4, 12]).all(|(group, length)| {
            group.len() == length && group.bytes().all(|byte| byte.is_ascii_hexdigit())
        })
}

fn uuid_v5(namespace: &[u8; 16], name: &str) -> String {
    let mut hasher = Sha1::new();
    hasher.update(namespace);
    hasher.update(name.as_bytes());
    let digest = hasher.finalize();
    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&digest[..16]);
    bytes[6] = (bytes[6] & 0x0f) | 0x50;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let text = hex(&bytes);
    format!(
        "{}-{}-{}-{}-{}",
        &text[..8],
        &text[8..12],
        &text[12..16],
        &text[16..20],
        &text[20..]
    )
}

pub fn object_key(object_id: &str) -> String {
    if is_uuid(object_id) {
        object_id.to_owned()
    } else {
        uuid_v5(&URL_NAMESPACE, &format!("{OBJECT_KEY_PREFIX}{object_id}"))
    }
}

pub fn object_doc_id(object_id: &str) -> String {
    format!("{OBJECT_PREFIX}{}", object_key(object_id))
}

pub fn canonical_doc_id(doc_id: &str) -> String {
    match parse_doc_id(doc_id) {
        Some(DocKind::Object(id)) => object_doc_id(&id),
        _ => doc_id.to_owned(),
    }
}

pub fn is_valid_doc_id(doc_id: &str) -> bool {
    if doc_id.len() >= LARGEST_DOC_ID_BYTES {
        return false;
    }
    match parse_doc_id(doc_id) {
        Some(DocKind::Object(key)) => is_uuid(&key),
        Some(_) => true,
        None => false,
    }
}

pub fn board_doc_id(board_id: &str) -> String {
    format!("{BOARD_PREFIX}{board_id}")
}

pub fn board_id_for_path(relative_path: &str) -> String {
    let normalized = relative_path.replace('\\', "/");
    let cut = normalized.len().saturating_sub(BOARD_SUFFIX.len());
    match normalized.get(cut..) {
        Some(suffix) if suffix.eq_ignore_ascii_case(BOARD_SUFFIX) => normalized[..cut].to_owned(),
        _ => normalized,
    }
}

pub fn parse_doc_id(doc_id: &str) -> Option<DocKind> {
    if doc_id == SPACE_DOC {
        return Some(DocKind::Space);
    }
    if let Some(id) = doc_id.strip_prefix(OBJECT_PREFIX) {
        return (!id.is_empty()).then(|| DocKind::Object(id.to_owned()));
    }
    if let Some(id) = doc_id.strip_prefix(BOARD_PREFIX) {
        return (!id.is_empty()).then(|| DocKind::Board(id.to_owned()));
    }
    None
}

fn split_fields(object: &ObjectDocument) -> (FieldMap, Mapping) {
    let mut fields = FieldMap::new();
    let mut extra = Mapping::new();
    for (name, value) in &object.fields {
        if field_spec(&object.object_type, name).is_some() {
            fields.insert(name.clone(), value.clone());
        } else {
            extra.insert(YamlValue::from(name.as_str()), value_to_yaml(value));
        }
    }
    for (key, value) in &object.extra {
        if !extra.contains_key(key) {
            extra.insert(key.clone(), value.clone());
        }
    }
    (fields, extra)
}

pub fn write_object(txn: &mut TransactionMut, _doc: &Doc, object: &ObjectDocument) {
    let head = txn.get_or_insert_map(HEAD);
    head.try_update(txn, KEY_ID, object.id.as_str());
    head.try_update(txn, KEY_TYPE, object.object_type.as_str());
    head.try_update(txn, KEY_TITLE, object.title.as_str());
    head.try_update(txn, KEY_CREATED, object.created.as_str());
    head.try_update(txn, KEY_UPDATED, object.updated.as_str());
    let (fields, extra) = split_fields(object);
    write_fields(txn, &fields);
    let tags = txn.get_or_insert_array(TAGS);
    write_strings(txn, &tags, &object.tags);
    write_relations(txn, &object.relations);
    write_extra(txn, &extra);
    let body = txn.get_or_insert_text(BODY);
    write_text(txn, &body, &object.body);
}

pub fn adopt_fields(space: &SpaceDescription, object: &mut ObjectDocument) {
    let definitions = space.fields_of(&object.object_type);
    for definition in definitions {
        if object.fields.contains_key(&definition.name) {
            continue;
        }
        if let Some(value) = object.extra.shift_remove(definition.name.as_str())
            && let Some(value) = lenient_value(definition, &value)
        {
            object.fields.insert(definition.name.clone(), value);
        }
    }
    let added: Vec<_> = definitions
        .iter()
        .filter(|definition| !definition.builtin)
        .cloned()
        .collect();
    apply_defaults(&added, &mut object.fields);
}

pub fn read_object_in(space: &SpaceDescription, doc: &Doc) -> Option<ObjectDocument> {
    let mut object = read_object(doc)?;
    adopt_fields(space, &mut object);
    Some(object)
}

pub fn object_head_id(doc: &Doc) -> Option<String> {
    let txn = doc.transact();
    let head = txn.get_map(HEAD)?;
    string_at(&txn, &head, KEY_ID)
}

pub fn read_object(doc: &Doc) -> Option<ObjectDocument> {
    let txn = doc.transact();
    let head = txn.get_map(HEAD)?;
    let id = string_at(&txn, &head, KEY_ID)?;
    let object_type = ObjectType::parse(&string_at(&txn, &head, KEY_TYPE)?)?;
    Some(ObjectDocument {
        id,
        object_type,
        title: string_at(&txn, &head, KEY_TITLE).unwrap_or_default(),
        tags: txn
            .get_array(TAGS)
            .map(|tags| strings_of(&txn, &tags))
            .unwrap_or_default(),
        created: string_at(&txn, &head, KEY_CREATED).unwrap_or_default(),
        updated: string_at(&txn, &head, KEY_UPDATED).unwrap_or_default(),
        relations: read_relations(&txn),
        fields: read_fields(&txn),
        extra: read_extra(&txn),
        body: txn
            .get_text(BODY)
            .map(|body| body.get_string(&txn))
            .unwrap_or_default(),
    })
}

pub fn write_board(txn: &mut TransactionMut, _doc: &Doc, canvas: &Canvas) {
    let nodes: Vec<(String, JsonMap<String, JsonValue>)> = canvas
        .nodes
        .iter()
        .map(|node| (node.id.clone(), json_object(node)))
        .collect();
    let edges: Vec<(String, JsonMap<String, JsonValue>)> = canvas
        .edges
        .iter()
        .map(|edge| (edge.id.clone(), json_object(edge)))
        .collect();
    let node_map = txn.get_or_insert_map(NODES);
    write_elements(txn, &node_map, &nodes);
    let node_order = txn.get_or_insert_array(NODE_ORDER);
    let node_ids: Vec<String> = nodes.iter().map(|(id, _)| id.clone()).collect();
    write_strings(txn, &node_order, &node_ids);
    let edge_map = txn.get_or_insert_map(EDGES);
    write_elements(txn, &edge_map, &edges);
    let edge_order = txn.get_or_insert_array(EDGE_ORDER);
    let edge_ids: Vec<String> = edges.iter().map(|(id, _)| id.clone()).collect();
    write_strings(txn, &edge_order, &edge_ids);
    let meta = txn.get_or_insert_map(META);
    write_properties(txn, &meta, &canvas.extra);
}

pub fn read_board(doc: &Doc) -> Option<Canvas> {
    let txn = doc.transact();
    let node_map = txn.get_map(NODES);
    let edge_map = txn.get_map(EDGES);
    let meta = txn.get_map(META);
    if node_map.is_none() && edge_map.is_none() && meta.is_none() {
        return None;
    }
    let nodes = node_map
        .map(|map| read_elements::<CanvasNode, _>(&txn, &map, txn.get_array(NODE_ORDER)))
        .unwrap_or_default();
    let edges = edge_map
        .map(|map| read_elements::<CanvasEdge, _>(&txn, &map, txn.get_array(EDGE_ORDER)))
        .unwrap_or_default();
    let extra = meta
        .map(|meta| read_properties(&txn, &meta))
        .unwrap_or_default();
    Some(Canvas {
        nodes,
        edges,
        extra,
    })
}

pub fn set_object_entry(txn: &mut TransactionMut, _doc: &Doc, object_id: &str, entry: &SpaceEntry) {
    let objects = txn.get_or_insert_map(OBJECTS);
    let item = child_map(txn, &objects, object_id);
    item.try_update(txn, KEY_PATH, entry.path.as_str());
    item.try_update(txn, KEY_TYPE, entry.kind.as_str());
    item.try_update(txn, KEY_TRASHED, entry.trashed);
}

pub fn set_board_entry(txn: &mut TransactionMut, _doc: &Doc, board_id: &str, entry: &SpaceEntry) {
    let boards = txn.get_or_insert_map(BOARDS);
    let item = child_map(txn, &boards, board_id);
    item.try_update(txn, KEY_PATH, entry.path.as_str());
    item.try_update(txn, KEY_TRASHED, entry.trashed);
}

pub fn set_attachment(
    txn: &mut TransactionMut,
    _doc: &Doc,
    relative_path: &str,
    entry: &AttachmentEntry,
) {
    let attachments = txn.get_or_insert_map(ATTACHMENTS);
    let item = child_map(txn, &attachments, relative_path);
    item.try_update(txn, KEY_SHA256, entry.sha256.as_str());
    item.try_update(txn, KEY_SIZE, integer_any(entry.size as i64));
}

pub fn set_space_name(txn: &mut TransactionMut, _doc: &Doc, name: &str) {
    let meta = txn.get_or_insert_map(META);
    meta.try_update(txn, KEY_NAME, name);
}

pub fn space_name(doc: &Doc) -> Option<String> {
    let txn = doc.transact();
    let meta = txn.get_map(META)?;
    string_at(&txn, &meta, KEY_NAME)
}

pub fn set_space_file(txn: &mut TransactionMut, _doc: &Doc, text: Option<&str>) {
    let meta = txn.get_or_insert_map(META);
    match text {
        Some(text) => {
            meta.try_update(txn, KEY_SPACE_FILE, text);
        }
        None => {
            meta.remove(txn, KEY_SPACE_FILE);
        }
    }
}

pub fn space_file(doc: &Doc) -> Option<String> {
    let txn = doc.transact();
    let meta = txn.get_map(META)?;
    string_at(&txn, &meta, KEY_SPACE_FILE)
}

fn space_child<T: ReadTxn>(txn: &T, root: &str, key: &str) -> Option<MapRef> {
    match txn.get_map(root)?.get(txn, key)? {
        Out::YMap(map) => Some(map),
        _ => None,
    }
}

pub fn object_entry(doc: &Doc, object_id: &str) -> Option<SpaceEntry> {
    let txn = doc.transact();
    let item = space_child(&txn, OBJECTS, object_id)?;
    Some(SpaceEntry {
        path: string_at(&txn, &item, KEY_PATH)?,
        kind: string_at(&txn, &item, KEY_TYPE).unwrap_or_default(),
        trashed: bool_at(&txn, &item, KEY_TRASHED),
    })
}

pub fn board_entry(doc: &Doc, board_id: &str) -> Option<SpaceEntry> {
    let txn = doc.transact();
    let item = space_child(&txn, BOARDS, board_id)?;
    Some(SpaceEntry {
        path: string_at(&txn, &item, KEY_PATH)?,
        kind: BOARD_KIND.to_owned(),
        trashed: bool_at(&txn, &item, KEY_TRASHED),
    })
}

pub fn object_entries(doc: &Doc) -> Vec<(String, SpaceEntry)> {
    let txn = doc.transact();
    let Some(objects) = txn.get_map(OBJECTS) else {
        return Vec::new();
    };
    sorted_children(&txn, &objects)
        .into_iter()
        .filter_map(|(id, item)| {
            Some((
                id,
                SpaceEntry {
                    path: string_at(&txn, &item, KEY_PATH)?,
                    kind: string_at(&txn, &item, KEY_TYPE).unwrap_or_default(),
                    trashed: bool_at(&txn, &item, KEY_TRASHED),
                },
            ))
        })
        .collect()
}

pub fn board_entries(doc: &Doc) -> Vec<(String, SpaceEntry)> {
    let txn = doc.transact();
    let Some(boards) = txn.get_map(BOARDS) else {
        return Vec::new();
    };
    sorted_children(&txn, &boards)
        .into_iter()
        .filter_map(|(id, item)| {
            Some((
                id,
                SpaceEntry {
                    path: string_at(&txn, &item, KEY_PATH)?,
                    kind: BOARD_KIND.to_owned(),
                    trashed: bool_at(&txn, &item, KEY_TRASHED),
                },
            ))
        })
        .collect()
}

pub fn attachments(doc: &Doc) -> Vec<(String, AttachmentEntry)> {
    let txn = doc.transact();
    let Some(attachments) = txn.get_map(ATTACHMENTS) else {
        return Vec::new();
    };
    sorted_children(&txn, &attachments)
        .into_iter()
        .filter_map(|(path, item)| {
            let size = match item.get(&txn, KEY_SIZE) {
                Some(Out::Any(Any::Number(number))) => {
                    number.as_i64().and_then(|size| u64::try_from(size).ok())
                }
                _ => None,
            }?;
            Some((
                path,
                AttachmentEntry {
                    sha256: string_at(&txn, &item, KEY_SHA256)?,
                    size,
                },
            ))
        })
        .collect()
}

fn child_map(txn: &mut TransactionMut, parent: &MapRef, key: &str) -> MapRef {
    match parent.get(txn, key) {
        Some(Out::YMap(map)) => map,
        _ => parent.insert(txn, key, MapPrelim::default()),
    }
}

fn sorted_children<T: ReadTxn>(txn: &T, parent: &MapRef) -> Vec<(String, MapRef)> {
    let mut children: Vec<(String, MapRef)> = parent
        .iter(txn)
        .filter_map(|(key, value)| match value {
            Out::YMap(map) => Some((key.to_owned(), map)),
            _ => None,
        })
        .collect();
    children.sort_by(|first, second| first.0.cmp(&second.0));
    children
}

fn string_at<T: ReadTxn>(txn: &T, map: &MapRef, key: &str) -> Option<String> {
    match map.get(txn, key)? {
        Out::Any(Any::String(text)) => Some(text.to_string()),
        _ => None,
    }
}

fn bool_at<T: ReadTxn>(txn: &T, map: &MapRef, key: &str) -> bool {
    matches!(map.get(txn, key), Some(Out::Any(Any::Bool(true))))
}

fn integer_any(value: i64) -> Any {
    Any::Number(Number::Int(value))
}

fn integer_of(number: Number) -> Option<i64> {
    match number {
        Number::Int(value) => Some(value),
        Number::Float(value)
            if value.fract() == 0.0 && value.abs() <= LARGEST_EXACT_FLOAT_INTEGER =>
        {
            Some(value as i64)
        }
        Number::Float(_) => None,
    }
}

fn any_text(value: &Any) -> String {
    match value {
        Any::String(text) => text.to_string(),
        Any::Number(number) => match integer_of(*number) {
            Some(integer) => integer.to_string(),
            None => number.as_f64().unwrap_or_default().to_string(),
        },
        Any::Bool(flag) => flag.to_string(),
        other => {
            let mut text = String::new();
            other.to_json(&mut text);
            text
        }
    }
}

fn strings_of<T: ReadTxn>(txn: &T, array: &ArrayRef) -> Vec<String> {
    array
        .iter(txn)
        .filter_map(|value| match value {
            Out::Any(any) => Some(any_text(&any)),
            _ => None,
        })
        .collect()
}

fn array_values<T: ReadTxn>(txn: &T, array: &ArrayRef) -> Vec<Any> {
    array
        .iter(txn)
        .map(|value| match value {
            Out::Any(any) => any,
            _ => Any::Undefined,
        })
        .collect()
}

fn write_strings(txn: &mut TransactionMut, array: &ArrayRef, wanted: &[String]) {
    let current = array_values(txn, array);
    let wanted: Vec<Any> = wanted.iter().map(|item| Any::from(item.as_str())).collect();
    apply_list(txn, array, &current, &wanted);
}

fn write_text(txn: &mut TransactionMut, text: &TextRef, wanted: &str) {
    let current = text.get_string(txn);
    apply_text(txn, text, &current, wanted);
}

fn write_fields(txn: &mut TransactionMut, fields: &FieldMap) {
    let map = txn.get_or_insert_map(FIELDS);
    let stale: Vec<String> = map
        .keys(txn)
        .filter(|key| !fields.contains_key(*key))
        .map(str::to_owned)
        .collect();
    for key in stale {
        map.remove(txn, &key);
    }
    for (name, value) in fields {
        match value {
            FieldValue::Text(text) | FieldValue::Date(text) => {
                map.try_update(txn, name.as_str(), text.as_str());
            }
            FieldValue::Bool(flag) => {
                map.try_update(txn, name.as_str(), *flag);
            }
            FieldValue::Number(number) => {
                if read_field(txn, &map, name).and_then(|current| current.as_number())
                    != Some(*number)
                {
                    map.insert(txn, name.as_str(), Any::Number(Number::Float(*number)));
                }
            }
            FieldValue::Integer(number) => {
                if read_field(txn, &map, name) != Some(value.clone()) {
                    map.insert(txn, name.as_str(), integer_any(*number));
                }
            }
            FieldValue::List(items) => match map.get(txn, name) {
                Some(Out::YArray(array)) => write_strings(txn, &array, items),
                _ => {
                    map.insert(
                        txn,
                        name.as_str(),
                        ArrayPrelim::from(items.iter().map(|item| Any::from(item.as_str()))),
                    );
                }
            },
        }
    }
}

fn read_field<T: ReadTxn>(txn: &T, map: &MapRef, name: &str) -> Option<FieldValue> {
    match map.get(txn, name)? {
        Out::Any(Any::String(text)) => Some(FieldValue::Text(text.to_string())),
        Out::Any(Any::Number(number)) => Some(match (integer_of(number), number) {
            (Some(integer), _) => FieldValue::Integer(integer),
            (None, Number::Float(float)) => FieldValue::Number(float),
            (None, Number::Int(integer)) => FieldValue::Integer(integer),
        }),
        Out::Any(Any::Bool(flag)) => Some(FieldValue::Bool(flag)),
        Out::Any(other) => Some(FieldValue::Text(any_text(&other))),
        Out::YArray(array) => Some(FieldValue::List(strings_of(txn, &array))),
        _ => None,
    }
}

fn read_fields<T: ReadTxn>(txn: &T) -> FieldMap {
    let Some(map) = txn.get_map(FIELDS) else {
        return FieldMap::new();
    };
    let names: Vec<String> = map.keys(txn).map(str::to_owned).collect();
    names
        .into_iter()
        .filter_map(|name| read_field(txn, &map, &name).map(|value| (name, value)))
        .collect()
}

fn relation_parts(relation: &Relation) -> (String, String) {
    (
        relation.relation_type.as_str().to_owned(),
        relation.target_id.clone(),
    )
}

fn relation_prelim(relation: &Relation) -> MapPrelim {
    MapPrelim::from([
        (KEY_TYPE, Any::from(relation.relation_type.as_str())),
        (KEY_TARGET, Any::from(relation.target_id.as_str())),
    ])
}

fn relation_items<T: ReadTxn>(txn: &T, array: &ArrayRef) -> Vec<Option<(String, String)>> {
    array
        .iter(txn)
        .map(|value| match value {
            Out::YMap(map) => Some((
                string_at(txn, &map, KEY_TYPE)?,
                string_at(txn, &map, KEY_TARGET)?,
            )),
            _ => None,
        })
        .collect()
}

fn read_relations<T: ReadTxn>(txn: &T) -> Vec<Relation> {
    let Some(array) = txn.get_array(RELATIONS) else {
        return Vec::new();
    };
    relation_items(txn, &array)
        .into_iter()
        .flatten()
        .filter_map(|(relation_type, target_id)| {
            Some(Relation {
                relation_type: RelationType::parse(&relation_type)?,
                target_id,
            })
        })
        .collect()
}

fn write_relations(txn: &mut TransactionMut, relations: &[Relation]) {
    let array = txn.get_or_insert_array(RELATIONS);
    let current = relation_items(txn, &array);
    let wanted: Vec<Option<(String, String)>> = relations
        .iter()
        .map(|relation| Some(relation_parts(relation)))
        .collect();
    for (old_range, new_range) in list_changes(&current, &wanted) {
        let length = (old_range.end - old_range.start) as u32;
        if length > 0 {
            array.remove_range(txn, old_range.start as u32, length);
        }
        for (offset, relation) in relations[new_range].iter().enumerate() {
            array.insert(
                txn,
                (old_range.start + offset) as u32,
                relation_prelim(relation),
            );
        }
    }
}

fn yaml_key(key: &YamlValue) -> Option<String> {
    match key {
        YamlValue::String(text) => Some(text.clone()),
        _ => None,
    }
}

fn write_extra(txn: &mut TransactionMut, extra: &Mapping) {
    let wanted: Vec<(String, String)> = extra
        .iter()
        .filter_map(|(key, value)| Some((yaml_key(key)?, serde_json::to_string(value).ok()?)))
        .collect();
    let map = txn.get_or_insert_map(EXTRA);
    let keep: HashSet<&str> = wanted.iter().map(|(key, _)| key.as_str()).collect();
    let stale: Vec<String> = map
        .keys(txn)
        .filter(|key| !keep.contains(*key))
        .map(str::to_owned)
        .collect();
    for key in stale {
        map.remove(txn, &key);
    }
    for (key, json) in &wanted {
        map.try_update(txn, key.as_str(), json.as_str());
    }
    let order = txn.get_or_insert_array(EXTRA_ORDER);
    let keys: Vec<String> = wanted.into_iter().map(|(key, _)| key).collect();
    write_strings(txn, &order, &keys);
}

fn ordered_keys(mut present: Vec<String>, order: Vec<String>) -> Vec<String> {
    let available: HashSet<String> = present.iter().cloned().collect();
    let mut seen: HashSet<String> = HashSet::new();
    let mut keys: Vec<String> = order
        .into_iter()
        .filter(|key| available.contains(key) && seen.insert(key.clone()))
        .collect();
    present.sort();
    keys.extend(present.into_iter().filter(|key| !seen.contains(key)));
    keys
}

fn read_extra<T: ReadTxn>(txn: &T) -> Mapping {
    let Some(map) = txn.get_map(EXTRA) else {
        return Mapping::new();
    };
    let present: Vec<String> = map.keys(txn).map(str::to_owned).collect();
    let order = txn
        .get_array(EXTRA_ORDER)
        .map(|array| strings_of(txn, &array))
        .unwrap_or_default();
    ordered_keys(present, order)
        .into_iter()
        .filter_map(|key| {
            let json = string_at(txn, &map, &key)?;
            let value: YamlValue = serde_json::from_str(&json).ok()?;
            Some((YamlValue::String(key), value))
        })
        .collect()
}

fn json_object<T: serde::Serialize>(element: &T) -> JsonMap<String, JsonValue> {
    match serde_json::to_value(element) {
        Ok(JsonValue::Object(object)) => object,
        _ => JsonMap::new(),
    }
}

fn json_to_any(value: &JsonValue) -> Any {
    match value {
        JsonValue::Null => Any::Null,
        JsonValue::Bool(flag) => Any::Bool(*flag),
        JsonValue::Number(number) => match number.as_i64() {
            Some(integer) => integer_any(integer),
            None => Any::Number(Number::Float(number.as_f64().unwrap_or_default())),
        },
        JsonValue::String(text) => Any::from(text.as_str()),
        JsonValue::Array(_) | JsonValue::Object(_) => {
            Any::Buffer(serde_json::to_vec(value).unwrap_or_default().into())
        }
    }
}

fn any_to_json(value: &Any) -> Option<JsonValue> {
    match value {
        Any::Null | Any::Undefined => Some(JsonValue::Null),
        Any::Bool(flag) => Some(JsonValue::Bool(*flag)),
        Any::Number(Number::Int(integer)) => Some(JsonValue::from(*integer)),
        Any::Number(Number::Float(float)) => {
            if float.fract() == 0.0
                && float.abs() >= SMALLEST_ENCODED_FLOAT_INTEGER
                && float.abs() <= LARGEST_EXACT_FLOAT_INTEGER
            {
                Some(JsonValue::from(*float as i64))
            } else {
                serde_json::Number::from_f64(*float).map(JsonValue::Number)
            }
        }
        Any::String(text) => Some(JsonValue::String(text.to_string())),
        Any::Buffer(bytes) => serde_json::from_slice(bytes).ok(),
        Any::Array(items) => Some(JsonValue::Array(
            items.iter().filter_map(any_to_json).collect(),
        )),
        Any::Map(entries) => {
            let sorted: BTreeMap<&String, &Any> = entries.iter().collect();
            Some(JsonValue::Object(
                sorted
                    .into_iter()
                    .filter_map(|(key, value)| Some((key.clone(), any_to_json(value)?)))
                    .collect(),
            ))
        }
    }
}

fn write_properties(
    txn: &mut TransactionMut,
    map: &MapRef,
    properties: &JsonMap<String, JsonValue>,
) {
    let stale: Vec<String> = map
        .keys(txn)
        .filter(|key| !properties.contains_key(*key))
        .map(str::to_owned)
        .collect();
    for key in stale {
        map.remove(txn, &key);
    }
    for (key, value) in properties {
        map.try_update(txn, key.as_str(), json_to_any(value));
    }
}

fn read_properties<T: ReadTxn>(txn: &T, map: &MapRef) -> JsonMap<String, JsonValue> {
    let mut entries: Vec<(String, JsonValue)> = map
        .iter(txn)
        .filter_map(|(key, value)| match value {
            Out::Any(any) => Some((key.to_owned(), any_to_json(&any)?)),
            _ => None,
        })
        .collect();
    entries.sort_by(|first, second| first.0.cmp(&second.0));
    entries.into_iter().collect()
}

fn write_elements(
    txn: &mut TransactionMut,
    map: &MapRef,
    elements: &[(String, JsonMap<String, JsonValue>)],
) {
    let keep: HashSet<&str> = elements.iter().map(|(id, _)| id.as_str()).collect();
    let stale: Vec<String> = map
        .keys(txn)
        .filter(|key| !keep.contains(*key))
        .map(str::to_owned)
        .collect();
    for key in stale {
        map.remove(txn, &key);
    }
    for (id, properties) in elements {
        match map.get(txn, id) {
            Some(Out::YMap(element)) => write_properties(txn, &element, properties),
            _ => {
                let prelim: MapPrelim = properties
                    .iter()
                    .map(|(key, value)| (key.as_str(), json_to_any(value)))
                    .collect();
                map.insert(txn, id.as_str(), prelim);
            }
        }
    }
}

fn read_elements<E, T>(txn: &T, map: &MapRef, order: Option<ArrayRef>) -> Vec<E>
where
    E: serde::de::DeserializeOwned,
    T: ReadTxn,
{
    let present: Vec<String> = map.keys(txn).map(str::to_owned).collect();
    let order = order
        .map(|array| strings_of(txn, &array))
        .unwrap_or_default();
    ordered_keys(present, order)
        .into_iter()
        .filter_map(|id| match map.get(txn, &id) {
            Some(Out::YMap(element)) => {
                serde_json::from_value(JsonValue::Object(read_properties(txn, &element))).ok()
            }
            _ => None,
        })
        .collect()
}
