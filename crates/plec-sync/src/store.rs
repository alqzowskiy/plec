use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};

use plec_core::vault::{PLEC_FOLDER, write_atomic};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::SyncError;
use crate::protocol::{Reader, Writer};

const SYNC_FOLDER: &str = "sync";
const DOCS_FOLDER: &str = "docs";
const DOC_EXTENSION: &str = "bin";
const DOC_INDEX_FILE: &str = "index.json";
const LINK_FILE: &str = "link.json";
const PENDING_FILE: &str = "pending.log";
const QUARANTINE_FILE: &str = "quarantine.log";
const CURSOR_FILE: &str = "cursor.json";
const ATTACHMENTS_FILE: &str = "attachments.json";
const UNWRITTEN_FILE: &str = "unwritten.json";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Link {
    pub server: String,
    pub space_id: String,
    pub user_id: String,
}

#[derive(Default, Serialize, Deserialize)]
struct Cursor {
    last_seq: u64,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    full_fetch: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    space_id: Option<String>,
}

pub type PendingEntry = (u64, String, Vec<u8>);

const ACKNOWLEDGED: u64 = 0;
const COMPACT_AFTER_BYTES: usize = 1024 * 1024;

#[derive(Default)]
struct LogIndex {
    live: HashMap<u64, usize>,
    live_bytes: usize,
    file_bytes: usize,
}

impl LogIndex {
    fn insert(&mut self, request_id: u64, bytes: usize) {
        if let Some(previous) = self.live.insert(request_id, bytes) {
            self.live_bytes -= previous;
        }
        self.live_bytes += bytes;
        self.file_bytes += bytes;
    }

    fn remove(&mut self, request_id: u64) {
        if let Some(bytes) = self.live.remove(&request_id) {
            self.live_bytes -= bytes;
        }
    }
}

#[derive(Default)]
struct Shared {
    log: LogIndex,
}

#[derive(Clone)]
pub struct SyncStore {
    root: PathBuf,
    lock: Arc<Mutex<Shared>>,
    retired: Arc<AtomicBool>,
}

fn shared_lock(root: &Path) -> Arc<Mutex<Shared>> {
    static LOCKS: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<Shared>>>>> = OnceLock::new();
    let key = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    LOCKS
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .entry(key)
        .or_default()
        .clone()
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn doc_file_stem(doc_id: &str) -> String {
    hex(&Sha256::digest(doc_id.as_bytes()))
}

fn read_optional(path: &Path) -> Result<Option<Vec<u8>>, SyncError> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

fn read_json<T: for<'de> Deserialize<'de>>(path: &Path) -> Result<Option<T>, SyncError> {
    match read_optional(path)? {
        Some(bytes) => serde_json::from_slice(&bytes)
            .map(Some)
            .map_err(|error| SyncError::Parse(format!("{}: {error}", path.display()))),
        None => Ok(None),
    }
}

fn write_json<T: Serialize>(path: &Path, value: &T) -> Result<(), SyncError> {
    let mut text =
        serde_json::to_vec_pretty(value).map_err(|error| SyncError::Parse(error.to_string()))?;
    text.push(b'\n');
    write_atomic(path, &text)?;
    Ok(())
}

fn encode_record(request_id: u64, doc_id: &str, update: &[u8]) -> Vec<u8> {
    let mut writer = Writer::default();
    writer.varint(request_id);
    writer.string(doc_id);
    writer.bytes(update);
    writer.finish()
}

fn encode_acknowledgements(request_ids: &[u64]) -> Vec<u8> {
    let mut writer = Writer::default();
    for request_id in request_ids {
        writer.varint(*request_id);
    }
    encode_record(ACKNOWLEDGED, "", &writer.finish())
}

enum Record {
    Entry(PendingEntry),
    Acknowledged(Vec<u64>),
}

fn decode_records(bytes: &[u8]) -> (Vec<(Record, usize)>, usize) {
    let mut records = Vec::new();
    let mut valid = 0usize;
    while valid < bytes.len() {
        let mut reader = Reader::new(&bytes[valid..]);
        let record = (|| {
            let request_id = reader.varint()?;
            let doc_id = reader.string()?;
            let update = reader.bytes()?;
            if request_id != ACKNOWLEDGED || !doc_id.is_empty() {
                return Ok(Record::Entry((request_id, doc_id, update.to_vec())));
            }
            let mut ids = Reader::new(update);
            let mut acknowledged = Vec::new();
            while !ids.is_empty() {
                acknowledged.push(ids.varint()?);
            }
            Ok::<_, crate::ProtocolError>(Record::Acknowledged(acknowledged))
        })();
        match record {
            Ok(record) => {
                records.push((record, reader.position()));
                valid += reader.position();
            }
            Err(_) => break,
        }
    }
    (records, valid)
}

fn live_entries(records: Vec<(Record, usize)>) -> Vec<(PendingEntry, usize)> {
    let mut entries: Vec<Option<(PendingEntry, usize)>> = Vec::new();
    let mut positions: HashMap<u64, usize> = HashMap::new();
    for (record, length) in records {
        match record {
            Record::Entry(entry) => {
                if let Some(position) = positions.insert(entry.0, entries.len()) {
                    entries[position] = None;
                }
                entries.push(Some((entry, length)));
            }
            Record::Acknowledged(request_ids) => {
                for request_id in request_ids {
                    if let Some(position) = positions.remove(&request_id) {
                        entries[position] = None;
                    }
                }
            }
        }
    }
    entries.into_iter().flatten().collect()
}

pub fn existing_link(space_root: &Path) -> Result<Option<Link>, SyncError> {
    read_json(
        &space_root
            .join(PLEC_FOLDER)
            .join(SYNC_FOLDER)
            .join(LINK_FILE),
    )
}

impl SyncStore {
    pub fn open(space_root: &Path) -> Result<Self, SyncError> {
        let root = space_root.join(PLEC_FOLDER).join(SYNC_FOLDER);
        fs::create_dir_all(root.join(DOCS_FOLDER))?;
        let lock = shared_lock(&root);
        let store = Self {
            root,
            lock,
            retired: Arc::new(AtomicBool::new(false)),
        };
        store.repair_pending()?;
        Ok(store)
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn guard(&self) -> Result<MutexGuard<'_, Shared>, SyncError> {
        let guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        if self.retired.load(Ordering::SeqCst) {
            return Err(SyncError::Io("the sync session has stopped".to_owned()));
        }
        Ok(guard)
    }

    pub(crate) fn revocable(&self) -> SyncStore {
        SyncStore {
            root: self.root.clone(),
            lock: self.lock.clone(),
            retired: Arc::new(AtomicBool::new(false)),
        }
    }

    pub(crate) fn retire(&self) {
        let _guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        self.retired.store(true, Ordering::SeqCst);
    }

    fn doc_path(&self, doc_id: &str) -> PathBuf {
        self.root
            .join(DOCS_FOLDER)
            .join(format!("{}.{DOC_EXTENSION}", doc_file_stem(doc_id)))
    }

    fn doc_index_path(&self) -> PathBuf {
        self.root.join(DOCS_FOLDER).join(DOC_INDEX_FILE)
    }

    fn pending_path(&self) -> PathBuf {
        self.root.join(PENDING_FILE)
    }

    pub fn link(&self) -> Result<Option<Link>, SyncError> {
        read_json(&self.root.join(LINK_FILE))
    }

    pub fn set_link(&self, link: &Link) -> Result<(), SyncError> {
        let previous = self
            .cursor()
            .ok()
            .and_then(|cursor| cursor.space_id)
            .or_else(|| self.link().ok().flatten().map(|known| known.space_id));
        if previous.is_some_and(|previous| previous != link.space_id) {
            self.wipe()?;
        }
        {
            let _guard = self.guard()?;
            write_json(&self.root.join(LINK_FILE), link)?;
        }
        self.update_cursor(|cursor| cursor.space_id = Some(link.space_id.clone()))
    }

    fn wipe(&self) -> Result<(), SyncError> {
        let mut shared = self.guard()?;
        let docs = self.root.join(DOCS_FOLDER);
        match fs::remove_dir_all(&docs) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        fs::create_dir_all(&docs)?;
        for name in [
            PENDING_FILE,
            QUARANTINE_FILE,
            CURSOR_FILE,
            ATTACHMENTS_FILE,
            UNWRITTEN_FILE,
        ] {
            match fs::remove_file(self.root.join(name)) {
                Ok(()) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error.into()),
            }
        }
        shared.log = LogIndex::default();
        Ok(())
    }

    pub fn remove_link(&self) -> Result<(), SyncError> {
        let _guard = self.guard()?;
        match fs::remove_file(self.root.join(LINK_FILE)) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn load_doc(&self, doc_id: &str) -> Result<Option<Vec<u8>>, SyncError> {
        read_optional(&self.doc_path(doc_id))
    }

    pub fn save_doc(&self, doc_id: &str, state: &[u8]) -> Result<(), SyncError> {
        let _guard = self.guard()?;
        write_atomic(&self.doc_path(doc_id), state)?;
        let mut index: BTreeMap<String, String> =
            read_json(&self.doc_index_path())?.unwrap_or_default();
        let stem = doc_file_stem(doc_id);
        if index.get(&stem).map(String::as_str) != Some(doc_id) {
            index.insert(stem, doc_id.to_owned());
            write_json(&self.doc_index_path(), &index)?;
        }
        Ok(())
    }

    pub fn indexed_doc_ids(&self) -> Result<Vec<String>, SyncError> {
        let index: BTreeMap<String, String> =
            read_json(&self.doc_index_path())?.unwrap_or_default();
        let mut ids: Vec<String> = index.into_values().collect();
        ids.sort();
        ids.dedup();
        Ok(ids)
    }

    pub fn doc_ids(&self) -> Result<Vec<String>, SyncError> {
        let index: BTreeMap<String, String> =
            read_json(&self.doc_index_path())?.unwrap_or_default();
        let mut ids: Vec<String> = index
            .into_values()
            .filter(|doc_id| self.doc_path(doc_id).is_file())
            .collect();
        ids.sort();
        ids.dedup();
        Ok(ids)
    }

    fn append_to_log(&self, record: &[u8], durable: bool) -> Result<(), SyncError> {
        let path = self.pending_path();
        let mut file = OpenOptions::new().create(true).append(true).open(&path)?;
        let previous = file.metadata()?.len();
        let written = file
            .write_all(record)
            .and_then(|()| if durable { file.sync_data() } else { Ok(()) });
        if let Err(error) = written {
            let _ = file.set_len(previous);
            return Err(error.into());
        }
        Ok(())
    }

    pub fn append_pending(
        &self,
        request_id: u64,
        doc_id: &str,
        update: &[u8],
    ) -> Result<(), SyncError> {
        let mut shared = self.guard()?;
        let record = encode_record(request_id, doc_id, update);
        self.append_to_log(&record, true)?;
        shared.log.insert(request_id, record.len());
        Ok(())
    }

    pub fn pending(&self) -> Result<Vec<PendingEntry>, SyncError> {
        let bytes = read_optional(&self.pending_path())?.unwrap_or_default();
        Ok(live_entries(decode_records(&bytes).0)
            .into_iter()
            .map(|(entry, _)| entry)
            .collect())
    }

    pub fn acknowledge(&self, request_id: u64) -> Result<(), SyncError> {
        self.acknowledge_all(&[request_id])
    }

    pub fn acknowledge_all(&self, request_ids: &[u64]) -> Result<(), SyncError> {
        let mut shared = self.guard()?;
        self.acknowledge_locked(&mut shared, request_ids)
    }

    pub fn quarantine(&self, entry: &PendingEntry) -> Result<(), SyncError> {
        let mut shared = self.guard()?;
        let (request_id, doc_id, update) = entry;
        let path = self.root.join(QUARANTINE_FILE);
        let mut file = OpenOptions::new().create(true).append(true).open(&path)?;
        file.write_all(&encode_record(*request_id, doc_id, update))?;
        file.sync_data()?;
        self.acknowledge_locked(&mut shared, &[*request_id])
    }

    pub fn quarantined(&self) -> Result<Vec<PendingEntry>, SyncError> {
        let bytes = read_optional(&self.root.join(QUARANTINE_FILE))?.unwrap_or_default();
        Ok(live_entries(decode_records(&bytes).0)
            .into_iter()
            .map(|(entry, _)| entry)
            .collect())
    }

    fn acknowledge_locked(
        &self,
        shared: &mut Shared,
        request_ids: &[u64],
    ) -> Result<(), SyncError> {
        let known: Vec<u64> = request_ids
            .iter()
            .copied()
            .filter(|request_id| shared.log.live.contains_key(request_id))
            .collect::<HashSet<u64>>()
            .into_iter()
            .collect();
        if known.is_empty() {
            return Ok(());
        }
        let record = encode_acknowledgements(&known);
        self.append_to_log(&record, false)?;
        shared.log.file_bytes += record.len();
        for request_id in known {
            shared.log.remove(request_id);
        }
        let dead = shared.log.file_bytes - shared.log.live_bytes;
        if shared.log.live.is_empty()
            || (dead > COMPACT_AFTER_BYTES && dead > shared.log.live_bytes)
        {
            self.compact_pending(shared)?;
        }
        Ok(())
    }

    fn compact_pending(&self, shared: &mut Shared) -> Result<(), SyncError> {
        let path = self.pending_path();
        let bytes = read_optional(&path)?.unwrap_or_default();
        let (records, _) = decode_records(&bytes);
        let mut index = LogIndex::default();
        let mut kept = Vec::new();
        for ((request_id, doc_id, update), _) in live_entries(records) {
            let record = encode_record(request_id, &doc_id, &update);
            index.insert(request_id, record.len());
            kept.extend_from_slice(&record);
        }
        write_atomic(&path, &kept)?;
        shared.log = index;
        Ok(())
    }

    fn repair_pending(&self) -> Result<(), SyncError> {
        let mut shared = self.guard()?;
        let path = self.pending_path();
        let bytes = read_optional(&path)?.unwrap_or_default();
        let (records, valid) = decode_records(&bytes);
        if valid < bytes.len() {
            write_atomic(&path, &bytes[..valid])?;
        }
        let mut index = LogIndex {
            file_bytes: valid,
            ..LogIndex::default()
        };
        for ((request_id, _, _), length) in live_entries(records) {
            index.live.insert(request_id, length);
            index.live_bytes += length;
        }
        shared.log = index;
        Ok(())
    }

    fn cursor(&self) -> Result<Cursor, SyncError> {
        Ok(read_json::<Cursor>(&self.root.join(CURSOR_FILE))?.unwrap_or_default())
    }

    fn update_cursor(&self, change: impl FnOnce(&mut Cursor)) -> Result<(), SyncError> {
        let _guard = self.guard()?;
        let mut cursor = self.cursor().unwrap_or_default();
        change(&mut cursor);
        write_json(&self.root.join(CURSOR_FILE), &cursor)
    }

    pub fn last_seq(&self) -> Result<u64, SyncError> {
        Ok(self.cursor()?.last_seq)
    }

    pub fn set_last_seq(&self, seq: u64) -> Result<(), SyncError> {
        self.update_cursor(|cursor| cursor.last_seq = seq)
    }

    pub fn needs_full_fetch(&self) -> Result<bool, SyncError> {
        Ok(self.cursor()?.full_fetch)
    }

    pub fn set_full_fetch(&self, needed: bool) -> Result<(), SyncError> {
        self.update_cursor(|cursor| cursor.full_fetch = needed)
    }

    pub fn unwritten(&self) -> Result<BTreeMap<String, String>, SyncError> {
        Ok(read_json(&self.root.join(UNWRITTEN_FILE))?.unwrap_or_default())
    }

    pub fn set_unwritten(&self, files: &BTreeMap<String, String>) -> Result<(), SyncError> {
        let _guard = self.guard()?;
        let path = self.root.join(UNWRITTEN_FILE);
        if files.is_empty() {
            return match fs::remove_file(path) {
                Ok(()) => Ok(()),
                Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
                Err(error) => Err(error.into()),
            };
        }
        write_json(&path, files)
    }

    pub fn attachment_hashes(&self) -> Result<BTreeMap<String, String>, SyncError> {
        Ok(read_json(&self.root.join(ATTACHMENTS_FILE))?.unwrap_or_default())
    }

    pub fn set_attachment_hashes(
        &self,
        hashes: &BTreeMap<String, String>,
    ) -> Result<(), SyncError> {
        let _guard = self.guard()?;
        write_json(&self.root.join(ATTACHMENTS_FILE), hashes)
    }
}
