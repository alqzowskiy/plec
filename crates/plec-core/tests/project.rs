use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use plec_core::{
    ActivityAction, FieldValue, Freshness, Language, NoteStaleness, ObjectDraft, ObjectType,
    RootState, SpacePreset, SpaceSetup, StaleReason, Workspace,
};
use tempfile::TempDir;

fn git_works() -> bool {
    let works = Command::new("git")
        .arg("--version")
        .output()
        .is_ok_and(|output| output.status.success());
    if !works {
        eprintln!("git is not installed, skipping");
    }
    works
}

fn git(folder: &Path, arguments: &[&str]) -> String {
    let output = Command::new("git")
        .arg("-C")
        .arg(folder)
        .args([
            "-c",
            "user.name=Plec Tests",
            "-c",
            "user.email=tests@plec.invalid",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "core.hooksPath=/dev/null",
        ])
        .args(arguments)
        .output()
        .expect("git runs");
    assert!(
        output.status.success(),
        "git {arguments:?} failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).trim().to_owned()
}

fn write(path: &Path, text: &str) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("folder");
    }
    fs::write(path, text).expect("write");
}

fn commit_all(repository: &Path, message: &str) -> String {
    git(repository, &["add", "-A"]);
    git(repository, &["commit", "-q", "-m", message]);
    git(repository, &["rev-parse", "HEAD"])
}

fn set_modified(path: &Path, moment: SystemTime) {
    fs::File::options()
        .write(true)
        .open(path)
        .expect("open")
        .set_modified(moment)
        .expect("set modified");
}

fn an_hour_ago() -> SystemTime {
    SystemTime::now() - Duration::from_secs(3600)
}

fn in_an_hour() -> SystemTime {
    SystemTime::now() + Duration::from_secs(3600)
}

struct Project {
    _directory: TempDir,
    code: PathBuf,
    workspace: Arc<Workspace>,
}

fn project_with(prepare: impl FnOnce(&Path) -> PathBuf) -> Project {
    let directory = tempfile::tempdir().expect("tempdir");
    let code = prepare(directory.path());
    let workspace = Workspace::create_space(
        directory.path().join("Memory"),
        SpacePreset::Project,
        Language::English,
        &SpaceSetup {
            seeds_starter_data: false,
            project_root: Some(code.clone()),
        },
    )
    .expect("project space");
    Project {
        _directory: directory,
        code,
        workspace,
    }
}

fn repository_project() -> Project {
    project_with(|folder| {
        let code = folder.join("code");
        fs::create_dir_all(&code).expect("code");
        git(&code, &["init", "-q", "--initial-branch=main"]);
        write(&code.join("src/sync.rs"), "pub fn sync() {}\n");
        write(&code.join("src/lib.rs"), "pub mod sync;\n");
        write(&code.join("docs/guide/start.md"), "# Start\n");
        write(&code.join("crates/core/Cargo.toml"), "[package]\n");
        commit_all(&code, "first");
        code
    })
}

fn module() -> ObjectType {
    ObjectType::new("module").expect("module")
}

fn note(
    workspace: &Workspace,
    object_type: ObjectType,
    title: &str,
    sources: &[&str],
    verified: Option<&str>,
) -> String {
    let mut draft = ObjectDraft::titled(object_type, title);
    if !sources.is_empty() {
        draft.fields.insert(
            "sources".to_owned(),
            FieldValue::List(sources.iter().map(|source| (*source).to_owned()).collect()),
        );
    }
    if let Some(verified) = verified {
        draft
            .fields
            .insert("verified".to_owned(), FieldValue::Text(verified.to_owned()));
    }
    workspace.create_object(draft).expect("note").id
}

fn staleness(workspace: &Workspace, id: &str) -> NoteStaleness {
    workspace
        .note_staleness(id)
        .expect("staleness")
        .expect("a project note")
}

#[test]
fn committed_changes_make_a_note_stale_until_it_is_checked_again() {
    if !git_works() {
        return;
    }
    let project = repository_project();
    let workspace = &project.workspace;
    let first = git(&project.code, &["rev-parse", "HEAD"]);
    let stored = workspace
        .space_description()
        .project
        .as_ref()
        .and_then(|settings| settings.root.clone());
    assert_eq!(stored.as_deref(), Some("../code"));
    let sync = note(workspace, module(), "Sync", &["src/sync.rs"], Some(&first));

    let fresh = staleness(workspace, &sync);
    assert_eq!(fresh.state, Freshness::Fresh);
    assert_eq!(fresh.reason, None);
    assert_eq!(fresh.source_paths(), vec!["src/sync.rs"]);
    assert!(fresh.missing().is_empty());

    write(
        &project.code.join("src/lib.rs"),
        "pub mod sync;\npub mod net;\n",
    );
    commit_all(&project.code, "unrelated");
    assert_eq!(staleness(workspace, &sync).state, Freshness::Fresh);

    write(
        &project.code.join("src/sync.rs"),
        "pub fn sync() { todo!() }\n",
    );
    let second = commit_all(&project.code, "change sync");
    let stale = staleness(workspace, &sync);
    assert_eq!(stale.state, Freshness::Stale);
    assert_eq!(stale.reason, Some(StaleReason::SourcesChanged));
    assert_eq!(stale.changed(), vec!["src/sync.rs"]);
    assert_eq!(workspace.stale_notes().expect("stale").len(), 1);

    let status = workspace
        .project_status()
        .expect("status")
        .expect("a project");
    assert_eq!(status.root_state, RootState::Ready);
    assert!(status.is_git);
    assert_eq!(status.head.as_deref(), Some(second.as_str()));
    assert_eq!(status.branch.as_deref(), Some("main"));
    assert_eq!((status.notes, status.stale, status.fresh), (1, 1, 0));

    workspace.set_actor("Claude Code", "session-1");
    let checked = workspace.mark_verified(&sync).expect("mark");
    assert_eq!(
        checked.fields.get("verified"),
        Some(&FieldValue::Text(second.clone()))
    );
    assert_eq!(staleness(workspace, &sync).state, Freshness::Fresh);
    assert!(workspace.stale_notes().expect("stale").is_empty());
    let activity = workspace.list_activity(5).expect("activity");
    assert_eq!(activity[0].action, ActivityAction::Updated);
    assert_eq!(activity[0].subject, "Sync");
}

#[test]
fn uncommitted_and_untracked_changes_count_when_they_are_newer_than_the_note() {
    if !git_works() {
        return;
    }
    let project = repository_project();
    let workspace = &project.workspace;
    let head = git(&project.code, &["rev-parse", "HEAD"]);
    let sync = note(workspace, module(), "Sync", &["src"], Some(&head));
    assert_eq!(staleness(workspace, &sync).state, Freshness::Fresh);

    let edited = project.code.join("src/sync.rs");
    write(&edited, "pub fn sync() { loop {} }\n");
    set_modified(&edited, an_hour_ago());
    assert_eq!(
        staleness(workspace, &sync).state,
        Freshness::Fresh,
        "an edit the note was written after is already in the note"
    );

    set_modified(&edited, in_an_hour());
    let stale = staleness(workspace, &sync);
    assert_eq!(stale.state, Freshness::Stale);
    assert_eq!(stale.changed(), vec!["src/sync.rs"]);

    let added = project.code.join("src/net/socket.rs");
    write(&added, "pub struct Socket;\n");
    set_modified(&added, in_an_hour());
    assert_eq!(
        staleness(workspace, &sync).changed(),
        vec!["src/net/socket.rs", "src/sync.rs"]
    );

    fs::remove_file(project.code.join("src/lib.rs")).expect("delete");
    assert!(
        staleness(workspace, &sync)
            .changed()
            .contains(&"src/lib.rs".to_owned())
    );
}

#[test]
fn a_note_needs_a_known_commit_and_sources_to_be_judged() {
    if !git_works() {
        return;
    }
    let project = repository_project();
    let workspace = &project.workspace;
    let never = note(workspace, module(), "Never checked", &["src/sync.rs"], None);
    let judged = staleness(workspace, &never);
    assert_eq!(judged.state, Freshness::Stale);
    assert_eq!(judged.reason, Some(StaleReason::NeverVerified));
    assert!(judged.changed().is_empty());

    let gone = note(
        workspace,
        module(),
        "Rebased away",
        &["src/sync.rs"],
        Some("deadbeefdeadbeef"),
    );
    assert_eq!(
        staleness(workspace, &gone).reason,
        Some(StaleReason::UnknownCommit)
    );
    let named = note(
        workspace,
        module(),
        "Branch name",
        &["src/sync.rs"],
        Some("main"),
    );
    assert_eq!(
        staleness(workspace, &named).reason,
        Some(StaleReason::UnknownCommit)
    );

    let head = git(&project.code, &["rev-parse", "HEAD"]);
    let empty = note(workspace, module(), "No sources", &[], Some(&head));
    let judged = staleness(workspace, &empty);
    assert_eq!(judged.state, Freshness::Unknown);
    assert_eq!(judged.reason, Some(StaleReason::NoSources));

    let typo = note(
        workspace,
        module(),
        "Typo",
        &["src/snyc.rs", "../outside.rs"],
        Some(&head),
    );
    let judged = staleness(workspace, &typo);
    assert_eq!(judged.state, Freshness::Fresh);
    assert_eq!(judged.missing(), vec!["src/snyc.rs", "../outside.rs"]);

    let short = note(
        workspace,
        module(),
        "Short hash",
        &["src"],
        Some(&head[..8]),
    );
    assert_eq!(staleness(workspace, &short).state, Freshness::Fresh);

    let task = note(
        workspace,
        ObjectType::new("task").expect("task"),
        "Ship",
        &["src"],
        None,
    );
    assert_eq!(workspace.note_staleness(&task).expect("task"), None);
    let refused = workspace
        .mark_verified(&task)
        .expect_err("tasks are not checked");
    assert_eq!(refused.code(), "invalid_argument");
    assert!(workspace.note_staleness("no-such-note").is_err());
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert_eq!(status.notes, 6);
}

#[test]
fn globs_and_folders_cover_the_files_beneath_them() {
    if !git_works() {
        return;
    }
    let project = repository_project();
    let workspace = &project.workspace;
    let head = git(&project.code, &["rev-parse", "HEAD"]);
    let rust = note(workspace, module(), "Rust", &["src/**/*.rs"], Some(&head));
    let docs = note(workspace, module(), "Docs", &["docs/"], Some(&head));
    let manifests = note(
        workspace,
        module(),
        "Manifests",
        &["crates/*/Cargo.toml"],
        Some(&head),
    );
    let top = note(workspace, module(), "Readme", &["*.md"], Some(&head));
    for id in [&rust, &docs, &manifests] {
        assert_eq!(staleness(workspace, id).state, Freshness::Fresh, "{id}");
    }
    assert_eq!(staleness(workspace, &top).missing(), vec!["*.md"]);

    write(&project.code.join("src/net/wire/frame.txt"), "not rust\n");
    write(&project.code.join("docs/guide/start.md"), "# Start here\n");
    write(
        &project.code.join("crates/core/sub/Cargo.toml"),
        "[package]\n",
    );
    write(&project.code.join("README.md"), "# Code\n");
    commit_all(&project.code, "docs");
    assert_eq!(staleness(workspace, &rust).state, Freshness::Fresh);
    assert_eq!(staleness(workspace, &manifests).state, Freshness::Fresh);
    assert_eq!(
        staleness(workspace, &docs).changed(),
        vec!["docs/guide/start.md"]
    );
    assert_eq!(staleness(workspace, &top).changed(), vec!["README.md"]);

    write(
        &project.code.join("src/net/wire/frame.rs"),
        "pub struct Frame;\n",
    );
    write(
        &project.code.join("crates/core/Cargo.toml"),
        "[package]\nname = \"core\"\n",
    );
    commit_all(&project.code, "rust");
    assert_eq!(
        staleness(workspace, &rust).changed(),
        vec!["src/net/wire/frame.rs"]
    );
    assert_eq!(
        staleness(workspace, &manifests).changed(),
        vec!["crates/core/Cargo.toml"]
    );
}

#[test]
fn a_project_inside_a_repository_uses_paths_relative_to_its_own_root() {
    if !git_works() {
        return;
    }
    let project = project_with(|folder| {
        let repository = folder.join("monorepo");
        fs::create_dir_all(&repository).expect("repository");
        git(&repository, &["init", "-q"]);
        write(&repository.join("apps/web/src/app.ts"), "export {}\n");
        write(&repository.join("apps/api/src/app.ts"), "export {}\n");
        commit_all(&repository, "first");
        repository.join("apps/web")
    });
    let workspace = &project.workspace;
    let repository = project
        .code
        .parent()
        .and_then(Path::parent)
        .expect("repository");
    let head = git(repository, &["rev-parse", "HEAD"]);
    let web = note(workspace, module(), "Web", &["src"], Some(&head));
    write(
        &repository.join("apps/api/src/app.ts"),
        "export const api = 1\n",
    );
    commit_all(repository, "api");
    assert_eq!(staleness(workspace, &web).state, Freshness::Fresh);
    write(
        &repository.join("apps/web/src/app.ts"),
        "export const web = 1\n",
    );
    commit_all(repository, "web");
    assert_eq!(staleness(workspace, &web).changed(), vec!["src/app.ts"]);

    let later = git(repository, &["rev-parse", "HEAD"]);
    workspace.mark_verified(&web).expect("mark");
    assert_eq!(staleness(workspace, &web).state, Freshness::Fresh);
    let edited = repository.join("apps/web/src/new.ts");
    write(&edited, "export {}\n");
    set_modified(&edited, in_an_hour());
    assert_eq!(staleness(workspace, &web).changed(), vec!["src/new.ts"]);
    assert_eq!(
        workspace
            .get_object(&web)
            .expect("note")
            .fields
            .get("verified"),
        Some(&FieldValue::Text(later))
    );
}

#[test]
fn without_git_a_source_newer_than_the_note_makes_it_stale() {
    let project = project_with(|folder| {
        let code = folder.join("plain");
        write(&code.join("main.rs"), "fn main() {}\n");
        write(&code.join("lib/net.rs"), "pub fn net() {}\n");
        write(&code.join("lib/disk.rs"), "pub fn disk() {}\n");
        for file in ["main.rs", "lib/net.rs", "lib/disk.rs"] {
            set_modified(&code.join(file), an_hour_ago());
        }
        code
    });
    let workspace = &project.workspace;
    let plain = note(
        workspace,
        module(),
        "Plain",
        &["main.rs", "lib", "lib/*.rs", "gone.rs"],
        None,
    );
    let judged = staleness(workspace, &plain);
    assert_eq!(judged.state, Freshness::Fresh, "{judged:?}");
    assert_eq!(judged.missing(), vec!["gone.rs"]);
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert!(!status.is_git);
    assert_eq!(status.head, None);

    set_modified(&project.code.join("lib/net.rs"), in_an_hour());
    let judged = staleness(workspace, &plain);
    assert_eq!(judged.state, Freshness::Stale);
    assert_eq!(judged.reason, Some(StaleReason::SourcesChanged));
    assert_eq!(judged.changed(), vec!["lib/net.rs"]);
    assert_eq!(judged.sources[1].changed, vec!["lib/net.rs"]);
    assert_eq!(judged.sources[2].changed, vec!["lib/net.rs"]);
    assert!(judged.sources[0].changed.is_empty());

    let refused = workspace.mark_verified(&plain).expect_err("no git");
    assert_eq!(refused.code(), "invalid_argument");
    assert!(
        refused.to_string().contains("not a git repository"),
        "{refused}"
    );
}

#[test]
fn a_missing_or_unset_root_leaves_staleness_unknown() {
    let directory = tempfile::tempdir().expect("tempdir");
    let base = fs::canonicalize(directory.path()).expect("canonical");
    let workspace = Workspace::create_space(
        base.join("Memory"),
        SpacePreset::Project,
        Language::English,
        &SpaceSetup::default(),
    )
    .expect("project space");
    let unset = note(&workspace, module(), "Unset", &["src"], Some("c99c96f"));
    let judged = staleness(&workspace, &unset);
    assert_eq!(judged.state, Freshness::Unknown);
    assert_eq!(judged.reason, Some(StaleReason::NoProjectRoot));
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert_eq!(status.root_state, RootState::NotSet);
    assert_eq!(status.unknown, 1);
    assert!(
        workspace
            .mark_verified(&unset)
            .expect_err("no root")
            .to_string()
            .contains("no code folder")
    );

    workspace
        .set_project_root(Some(&base.join("gone").display().to_string()))
        .expect("root");
    assert_eq!(
        workspace
            .space_description()
            .project
            .as_ref()
            .and_then(|project| project.root.as_deref()),
        Some("../gone")
    );
    let judged = staleness(&workspace, &unset);
    assert_eq!(judged.reason, Some(StaleReason::RootUnreachable));
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert_eq!(status.root_state, RootState::Missing);
    assert!(status.path.is_some_and(|path| path.ends_with("gone")));
    assert!(workspace.mark_verified(&unset).is_err());

    write(&base.join("file"), "not a folder");
    workspace
        .set_project_root(Some(&base.join("file").display().to_string()))
        .expect("root");
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert_eq!(status.root_state, RootState::NotAFolder);

    let research = Workspace::open(base.join("Research"), Language::English).expect("research");
    assert_eq!(research.project_report().expect("report"), None);
    assert!(research.stale_notes().expect("stale").is_empty());
    let idea = research
        .create_object(ObjectDraft::titled(ObjectType::IDEA, "Idea"))
        .expect("idea");
    assert_eq!(research.note_staleness(&idea.id).expect("idea"), None);
    let refused = research.mark_verified(&idea.id).expect_err("not a project");
    assert!(
        refused.to_string().contains("no project memory"),
        "{refused}"
    );
}

#[test]
fn staleness_follows_edits_commits_and_resets() {
    if !git_works() {
        return;
    }
    let project = repository_project();
    let workspace = &project.workspace;
    let first = git(&project.code, &["rev-parse", "HEAD"]);
    let ids: Vec<String> = (0..40)
        .map(|number| {
            note(
                workspace,
                module(),
                &format!("Module {number}"),
                &["src/sync.rs"],
                Some(&first),
            )
        })
        .collect();
    let count_stale = || workspace.stale_notes().expect("stale").len();
    assert_eq!(count_stale(), 0);

    let source = project.code.join("src/sync.rs");
    write(&source, "pub fn sync() { panic!() }\n");
    set_modified(&source, in_an_hour());
    assert_eq!(count_stale(), ids.len());

    git(&project.code, &["checkout", "--", "src/sync.rs"]);
    assert_eq!(count_stale(), 0, "a reverted edit is not a change");

    write(&source, "pub fn sync() { unimplemented!() }\n");
    commit_all(&project.code, "change");
    assert_eq!(count_stale(), ids.len());

    git(&project.code, &["reset", "-q", "--hard", &first]);
    assert_eq!(count_stale(), 0, "back at the checked commit");

    workspace
        .set_project_root(Some("../nowhere"))
        .expect("move root");
    let report = workspace
        .project_report()
        .expect("report")
        .expect("project");
    assert_eq!(report.status.unknown, ids.len() as u64);
    workspace
        .set_project_root(Some(&project.code.display().to_string()))
        .expect("root back");
    assert_eq!(count_stale(), 0);
}
