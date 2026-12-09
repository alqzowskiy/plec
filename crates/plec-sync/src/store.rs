use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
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
const CURSOR_FILE: &str = "cursor.json";
const ATTACHMENTS_FILE: &str = "attachments.json";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Link {
    pub server: String,
    pub space_id: String,
    pub user_id: String,
}

#[derive(Serialize, Deserialize)]
struct Cursor {
    last_seq: u64,
}

pub type PendingEntry = (u64, String, Vec<u8>);

#[derive(Clone)]
pub struct SyncStore {
    root: PathBuf,
    lock: Arc<Mutex<()>>,
}

fn shared_lock(root: &Path) -> Arc<Mutex<()>> {
    static LOCKS: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> = OnceLock::new();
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

fn decode_records(bytes: &[u8]) -> (Vec<PendingEntry>, usize) {
    let mut entries = Vec::new();
    let mut valid = 0usize;
    while valid < bytes.len() {
        let mut reader = Reader::new(&bytes[valid..]);
        let record = (|| {
            let request_id = reader.varint()?;
            let doc_id = reader.string()?;
            let update = reader.bytes()?.to_vec();
            Ok::<_, crate::ProtocolError>((request_id, doc_id, update))
        })();
        match record {
            Ok(entry) => {
                entries.push(entry);
                valid += reader.position();
            }
            Err(_) => break,
        }
    }
    (entries, valid)
}

impl SyncStore {
    pub fn open(space_root: &Path) -> Result<Self, SyncError> {
        let root = space_root.join(PLEC_FOLDER).join(SYNC_FOLDER);
        fs::create_dir_all(root.join(DOCS_FOLDER))?;
        let lock = shared_lock(&root);
        let store = Self { root, lock };
        store.repair_pending()?;
        Ok(store)
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn guard(&self) -> MutexGuard<'_, ()> {
        self.lock.lock().unwrap_or_else(PoisonError::into_inner)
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
        let _guard = self.guard();
        write_json(&self.root.join(LINK_FILE), link)
    }

    pub fn remove_link(&self) -> Result<(), SyncError> {
        let _guard = self.guard();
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
        let _guard = self.guard();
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

    pub fn append_pending(
        &self,
        request_id: u64,
        doc_id: &str,
        update: &[u8],
    ) -> Result<(), SyncError> {
        let _guard = self.guard();
        let path = self.pending_path();
        let mut file = OpenOptions::new().create(true).append(true).open(&path)?;
        let previous = file.metadata()?.len();
        let record = encode_record(request_id, doc_id, update);
        let written = file.write_all(&record).and_then(|()| file.sync_data());
        if let Err(error) = written {
            let _ = file.set_len(previous);
            return Err(error.into());
        }
        Ok(())
    }

    pub fn pending(&self) -> Result<Vec<PendingEntry>, SyncError> {
        let bytes = read_optional(&self.pending_path())?.unwrap_or_default();
        Ok(decode_records(&bytes).0)
    }

    pub fn acknowledge(&self, request_id: u64) -> Result<(), SyncError> {
        self.acknowledge_all(&[request_id])
    }

    pub fn acknowledge_all(&self, request_ids: &[u64]) -> Result<(), SyncError> {
        if request_ids.is_empty() {
            return Ok(());
        }
        let _guard = self.guard();
        let path = self.pending_path();
        let Some(bytes) = read_optional(&path)? else {
            return Ok(());
        };
        let acknowledged: HashSet<u64> = request_ids.iter().copied().collect();
        let (entries, _) = decode_records(&bytes);
        let kept: Vec<u8> = entries
            .iter()
            .filter(|(request_id, _, _)| !acknowledged.contains(request_id))
            .flat_map(|(request_id, doc_id, update)| encode_record(*request_id, doc_id, update))
            .collect();
        if kept.len() != bytes.len() {
            write_atomic(&path, &kept)?;
        }
        Ok(())
    }

    fn repair_pending(&self) -> Result<(), SyncError> {
        let _guard = self.guard();
        let path = self.pending_path();
        let Some(bytes) = read_optional(&path)? else {
            return Ok(());
        };
        let (_, valid) = decode_records(&bytes);
        if valid < bytes.len() {
            write_atomic(&path, &bytes[..valid])?;
        }
        Ok(())
    }

    pub fn last_seq(&self) -> Result<u64, SyncError> {
        Ok(read_json::<Cursor>(&self.root.join(CURSOR_FILE))?
            .map(|cursor| cursor.last_seq)
            .unwrap_or(0))
    }

    pub fn set_last_seq(&self, seq: u64) -> Result<(), SyncError> {
        let _guard = self.guard();
        write_json(&self.root.join(CURSOR_FILE), &Cursor { last_seq: seq })
    }

    pub fn attachment_hashes(&self) -> Result<BTreeMap<String, String>, SyncError> {
        Ok(read_json(&self.root.join(ATTACHMENTS_FILE))?.unwrap_or_default())
    }

    pub fn set_attachment_hashes(
        &self,
        hashes: &BTreeMap<String, String>,
    ) -> Result<(), SyncError> {
        let _guard = self.guard();
        write_json(&self.root.join(ATTACHMENTS_FILE), hashes)
    }
}
