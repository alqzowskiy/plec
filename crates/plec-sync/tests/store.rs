use std::fs::{self, OpenOptions};

use plec_core::{Language, Workspace};
use plec_sync::store::{Link, SyncStore, existing_link};

fn space() -> tempfile::TempDir {
    tempfile::tempdir().expect("tempdir")
}

fn link() -> Link {
    Link {
        server: "https://sync.example.test".to_owned(),
        space_id: "5b0c8c8e-1111-4a43-9d0c-6f1f8f1d2a11".to_owned(),
        user_id: "user_123".to_owned(),
    }
}

#[test]
fn the_link_round_trips_and_can_be_removed() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    assert_eq!(store.link().expect("no link"), None);
    store.set_link(&link()).expect("set link");
    assert_eq!(store.link().expect("link"), Some(link()));
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(reopened.link().expect("link"), Some(link()));
    let text = fs::read_to_string(directory.path().join(".plec/sync/link.json")).expect("file");
    let json: serde_json::Value = serde_json::from_str(&text).expect("json");
    assert_eq!(json["space_id"], "5b0c8c8e-1111-4a43-9d0c-6f1f8f1d2a11");
    assert_eq!(json["server"], "https://sync.example.test");
    assert_eq!(json["user_id"], "user_123");
    reopened.remove_link().expect("remove");
    reopened.remove_link().expect("removing twice is fine");
    assert_eq!(store.link().expect("no link"), None);
}

#[test]
fn looking_up_a_link_never_creates_the_sync_folder() {
    let directory = space();
    assert_eq!(existing_link(directory.path()).expect("lookup"), None);
    assert!(!directory.path().join(".plec").exists());
    let store = SyncStore::open(directory.path()).expect("open");
    assert_eq!(existing_link(directory.path()).expect("lookup"), None);
    store.set_link(&link()).expect("set link");
    assert_eq!(
        existing_link(directory.path()).expect("lookup"),
        Some(link())
    );
    store.remove_link().expect("remove");
    assert_eq!(existing_link(directory.path()).expect("lookup"), None);
}

#[test]
fn documents_are_saved_loaded_and_listed() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    assert_eq!(store.load_doc("space").expect("load"), None);
    store.save_doc("space", &[1, 2, 3]).expect("save");
    store.save_doc("o:abc", &[4]).expect("save");
    store.save_doc("b:Boards/План", &[5, 6]).expect("save");
    store.save_doc("o:abc", &[7, 8]).expect("overwrite");
    assert_eq!(store.load_doc("space").expect("load"), Some(vec![1, 2, 3]));
    assert_eq!(store.load_doc("o:abc").expect("load"), Some(vec![7, 8]));
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(
        reopened.doc_ids().expect("ids"),
        vec!["b:Boards/План", "o:abc", "space"]
    );
    let names: Vec<String> = fs::read_dir(directory.path().join(".plec/sync/docs"))
        .expect("docs folder")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| name.ends_with(".bin"))
        .collect();
    assert_eq!(names.len(), 3);
    assert!(names.iter().all(|name| name.len() == 64 + 4));
}

#[test]
fn pending_updates_are_kept_until_acknowledged() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    assert!(store.pending().expect("empty").is_empty());
    store.append_pending(1, "space", &[1]).expect("append");
    store.append_pending(2, "o:a", &[2, 2]).expect("append");
    store.append_pending(3, "b:Boards/X", &[]).expect("append");
    store.acknowledge(2).expect("acknowledge");
    assert_eq!(
        store.pending().expect("pending"),
        vec![
            (1, "space".to_owned(), vec![1]),
            (3, "b:Boards/X".to_owned(), Vec::new()),
        ]
    );
    store.acknowledge(42).expect("unknown ids are ignored");
    store
        .acknowledge_all(&[1, 3])
        .expect("acknowledge the rest");
    assert!(store.pending().expect("pending").is_empty());
    store
        .append_pending(4, "space", &[9])
        .expect("append after emptying");
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(
        reopened.pending().expect("pending"),
        vec![(4, "space".to_owned(), vec![9])]
    );
}

#[test]
fn a_record_cut_short_by_a_crash_is_ignored() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    store
        .append_pending(1, "space", &[1, 2, 3])
        .expect("append");
    store
        .append_pending(2, "o:a", &[4, 5, 6, 7])
        .expect("append");
    let log = directory.path().join(".plec/sync/pending.log");
    let length = fs::metadata(&log).expect("log").len();
    OpenOptions::new()
        .write(true)
        .open(&log)
        .expect("open log")
        .set_len(length - 3)
        .expect("cut");
    assert_eq!(
        store.pending().expect("pending"),
        vec![(1, "space".to_owned(), vec![1, 2, 3])]
    );
    let reopened = SyncStore::open(directory.path()).expect("reopen after the crash");
    reopened.append_pending(3, "o:b", &[8]).expect("append");
    assert_eq!(
        reopened.pending().expect("pending"),
        vec![
            (1, "space".to_owned(), vec![1, 2, 3]),
            (3, "o:b".to_owned(), vec![8]),
        ]
    );
}

#[test]
fn the_last_sequence_defaults_to_zero_and_persists() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    assert_eq!(store.last_seq().expect("default"), 0);
    store.set_last_seq(u64::MAX - 5).expect("set");
    assert_eq!(store.last_seq().expect("read"), u64::MAX - 5);
    store.set_last_seq(17).expect("set");
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(reopened.last_seq().expect("read"), 17);
}

#[test]
fn the_sync_folder_never_shows_up_in_the_space() {
    let directory = space();
    let root = directory.path().join("Space");
    let workspace =
        Workspace::open_with_starter_data(&root, Language::English, true).expect("open workspace");
    let before = workspace.counts().expect("counts");
    let store = SyncStore::open(&root).expect("open store");
    store.set_link(&link()).expect("link");
    store
        .save_doc("o:zz", b"---\ntitle: Quokkafish\n---\nQuokkafish body\n")
        .expect("save");
    store
        .append_pending(1, "o:zz", b"Quokkafish pending")
        .expect("pending");
    store.set_last_seq(3).expect("cursor");
    fs::write(
        root.join(".plec/sync/Quokkafish.md"),
        "---\ntitle: Quokkafish\n---\n",
    )
    .expect("stray markdown");
    workspace.refresh().expect("refresh");
    workspace.rebuild_index().expect("rebuild");
    assert_eq!(workspace.counts().expect("counts"), before);
    assert!(
        workspace
            .search("Quokkafish", &[], 10)
            .expect("search")
            .is_empty()
    );
}

fn ids(store: &SyncStore) -> Vec<u64> {
    store
        .pending()
        .expect("pending")
        .into_iter()
        .map(|(request_id, _, _)| request_id)
        .collect()
}

#[test]
fn acknowledgements_are_appended_instead_of_rewriting_the_log() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    for request_id in 1..=100u64 {
        store
            .append_pending(request_id, "space", &[request_id as u8; 40])
            .expect("append");
    }
    let log = directory.path().join(".plec/sync/pending.log");
    let before = fs::metadata(&log).expect("log");
    let mut length = before.len();
    for request_id in 1..=50u64 {
        store.acknowledge(request_id).expect("acknowledge");
        let now = fs::metadata(&log).expect("log");
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(now.ino(), before.ino(), "the log was rewritten");
        }
        assert!(now.len() > length);
        length = now.len();
    }
    assert_eq!(ids(&store), (51..=100).collect::<Vec<u64>>());
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(ids(&reopened), (51..=100).collect::<Vec<u64>>());
    reopened.append_pending(101, "o:x", &[1]).expect("append");
    reopened
        .acknowledge_all(&(51..=100).collect::<Vec<u64>>())
        .expect("acknowledge");
    assert_eq!(ids(&reopened), vec![101]);
    reopened.acknowledge(101).expect("acknowledge the last");
    assert!(ids(&reopened).is_empty());
    assert_eq!(fs::metadata(&log).expect("log").len(), 0);
}

#[test]
fn a_log_of_mostly_acknowledged_entries_is_compacted() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    for request_id in 1..=1_500u64 {
        store
            .append_pending(request_id, "space", &[7; 1_024])
            .expect("append");
    }
    let log = directory.path().join(".plec/sync/pending.log");
    let full = fs::metadata(&log).expect("log").len();
    for request_id in 1..=1_490u64 {
        store.acknowledge(request_id).expect("acknowledge");
    }
    assert!(fs::metadata(&log).expect("log").len() < full / 2);
    assert_eq!(ids(&store), (1_491..=1_500).collect::<Vec<u64>>());
    let reopened = SyncStore::open(directory.path()).expect("reopen");
    assert_eq!(ids(&reopened), (1_491..=1_500).collect::<Vec<u64>>());
}

#[test]
fn an_acknowledgement_cut_short_by_a_crash_is_ignored() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    store
        .append_pending(1, "space", &[1, 2, 3])
        .expect("append");
    store.append_pending(2, "o:a", &[4]).expect("append");
    store.acknowledge(1).expect("acknowledge");
    assert_eq!(ids(&store), vec![2]);
    let log = directory.path().join(".plec/sync/pending.log");
    let length = fs::metadata(&log).expect("log").len();
    OpenOptions::new()
        .write(true)
        .open(&log)
        .expect("open log")
        .set_len(length - 1)
        .expect("cut");
    let reopened = SyncStore::open(directory.path()).expect("reopen after the crash");
    assert_eq!(ids(&reopened), vec![1, 2]);
    reopened.append_pending(3, "o:b", &[8]).expect("append");
    reopened.acknowledge(2).expect("acknowledge");
    assert_eq!(ids(&reopened), vec![1, 3]);
}

#[test]
fn linking_to_another_space_starts_from_a_clean_sync_state() {
    let directory = space();
    let store = SyncStore::open(directory.path()).expect("open");
    let filled = |store: &SyncStore| {
        store.save_doc("space", &[1, 2, 3]).expect("save");
        store.append_pending(1, "space", &[4]).expect("append");
        store.set_last_seq(42).expect("cursor");
    };
    store.set_link(&link()).expect("link");
    filled(&store);
    store.set_link(&link()).expect("same link again");
    assert_eq!(store.last_seq().expect("cursor"), 42);
    assert_eq!(store.doc_ids().expect("ids"), vec!["space"]);
    let other = Link {
        space_id: "9f4e2a10-2222-4b4b-8c8c-0a0b0c0d0e0f".to_owned(),
        ..link()
    };
    store.set_link(&other).expect("re-share");
    assert_eq!(store.link().expect("link"), Some(other.clone()));
    assert_eq!(store.last_seq().expect("cursor"), 0);
    assert!(store.doc_ids().expect("ids").is_empty());
    assert!(store.pending().expect("pending").is_empty());
    filled(&store);
    store.remove_link().expect("unshare");
    store
        .set_link(&link())
        .expect("shared again as a new space");
    assert_eq!(store.last_seq().expect("cursor"), 0);
    assert!(store.doc_ids().expect("ids").is_empty());
    assert!(store.pending().expect("pending").is_empty());
}
