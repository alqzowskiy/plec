use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};

use crate::error::{PluraError, PluraResult};

const QUIET_PERIOD: Duration = Duration::from_millis(120);
const LONGEST_BATCH: Duration = Duration::from_millis(500);

pub struct WatchHandle {
    _watcher: RecommendedWatcher,
}

pub fn watch_folder(
    root: &Path,
    on_batch: impl Fn(Vec<PathBuf>) + Send + 'static,
) -> PluraResult<WatchHandle> {
    let (sender, receiver) = mpsc::channel::<notify::Result<Event>>();
    let mut watcher = notify::recommended_watcher(sender).map_err(watch_error)?;
    watcher
        .watch(root, RecursiveMode::Recursive)
        .map_err(watch_error)?;
    thread::Builder::new()
        .name("plura-watch".to_owned())
        .spawn(move || deliver_batches(&receiver, &on_batch))?;
    Ok(WatchHandle { _watcher: watcher })
}

fn watch_error(error: notify::Error) -> PluraError {
    PluraError::Io(format!("cannot watch the vault folder: {error}"))
}

fn deliver_batches(receiver: &Receiver<notify::Result<Event>>, on_batch: &impl Fn(Vec<PathBuf>)) {
    while let Ok(first) = receiver.recv() {
        let mut paths = Vec::new();
        collect_paths(first, &mut paths);
        let deadline = Instant::now() + LONGEST_BATCH;
        while Instant::now() < deadline {
            match receiver.recv_timeout(QUIET_PERIOD) {
                Ok(next) => collect_paths(next, &mut paths),
                Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => break,
            }
        }
        paths.sort();
        paths.dedup();
        if !paths.is_empty() {
            on_batch(paths);
        }
    }
}

fn collect_paths(event: notify::Result<Event>, paths: &mut Vec<PathBuf>) {
    if let Ok(event) = event
        && !matches!(event.kind, EventKind::Access(_))
    {
        paths.extend(event.paths);
    }
}
