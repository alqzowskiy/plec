use std::fs;
use std::process::Command;
use std::time::{Duration, SystemTime};

use plec_ffi::{
    Field, FieldValue, Freshness, Language, ObjectDraft, ObjectType, PlecFailure, ProjectRootState,
    SpacePreset, StaleReason, Workspace,
};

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

fn git(folder: &std::path::Path, arguments: &[&str]) -> String {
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
    assert!(output.status.success(), "git {arguments:?}");
    String::from_utf8_lossy(&output.stdout).trim().to_owned()
}

fn module_note(sources: &[&str], verified: Option<&str>) -> ObjectDraft {
    let mut fields = vec![Field {
        name: "sources".to_owned(),
        value: FieldValue::List {
            values: sources.iter().map(|source| (*source).to_owned()).collect(),
        },
    }];
    if let Some(verified) = verified {
        fields.push(Field {
            name: "verified".to_owned(),
            value: FieldValue::Text {
                value: verified.to_owned(),
            },
        });
    }
    ObjectDraft {
        object_type: ObjectType::new("module").expect("module"),
        title: "Sync".to_owned(),
        fields,
        tags: Vec::new(),
        body: String::new(),
    }
}

#[test]
fn the_bindings_report_staleness_and_mark_notes_as_checked() {
    if !git_works() {
        return;
    }
    let directory = tempfile::tempdir().expect("tempdir");
    let code = directory.path().join("app");
    fs::create_dir_all(&code).expect("code");
    git(&code, &["init", "-q"]);
    fs::write(code.join("sync.rs"), "pub fn sync() {}\n").expect("source");
    git(&code, &["add", "-A"]);
    git(&code, &["commit", "-q", "-m", "first"]);
    let first = git(&code, &["rev-parse", "HEAD"]);
    let workspace = Workspace::create(
        directory.path().join("Memory").display().to_string(),
        SpacePreset::Project,
        Language::English,
        false,
        Some(code.display().to_string()),
    )
    .expect("create");
    let note = workspace
        .create_object(module_note(&["sync.rs", "gone.rs"], Some(&first)))
        .expect("note");

    let report = workspace
        .project_report()
        .expect("report")
        .expect("project");
    assert_eq!(report.status.root_state, ProjectRootState::Ready);
    assert!(report.status.is_git);
    assert_eq!(report.status.head.as_deref(), Some(first.as_str()));
    assert_eq!(report.notes.len(), 1);
    assert_eq!(report.notes[0].state, Freshness::Fresh);
    assert!(!report.notes[0].sources[0].missing);
    assert!(report.notes[0].sources[1].missing);

    fs::write(code.join("sync.rs"), "pub fn sync() { retry() }\n").expect("edit");
    fs::File::options()
        .write(true)
        .open(code.join("sync.rs"))
        .expect("open")
        .set_modified(SystemTime::now() + Duration::from_secs(3600))
        .expect("touch");
    let stale = workspace
        .note_staleness(note.id.clone())
        .expect("staleness")
        .expect("a project note");
    assert_eq!(stale.state, Freshness::Stale);
    assert_eq!(stale.reason, Some(StaleReason::SourcesChanged));
    assert_eq!(stale.changed, vec!["sync.rs"]);
    assert_eq!(stale.sources[0].changed, vec!["sync.rs"]);
    assert_eq!(workspace.stale_notes().expect("stale").len(), 1);
    assert_eq!(
        workspace
            .project_status()
            .expect("status")
            .expect("project")
            .stale,
        1
    );

    git(&code, &["add", "-A"]);
    git(&code, &["commit", "-q", "-m", "retry"]);
    let second = git(&code, &["rev-parse", "HEAD"]);
    let checked = workspace.mark_verified(note.id.clone()).expect("mark");
    assert!(checked.fields.iter().any(|field| field.name == "verified"
        && field.value
            == FieldValue::Text {
                value: second.clone()
            }));
    assert!(workspace.stale_notes().expect("stale").is_empty());
}

#[test]
fn spaces_without_project_memory_or_git_answer_plainly() {
    let directory = tempfile::tempdir().expect("tempdir");
    let research = Workspace::open(
        directory.path().join("Research").display().to_string(),
        Language::English,
        false,
    )
    .expect("research");
    assert_eq!(research.project_report().expect("report"), None);
    assert_eq!(research.project_status().expect("status"), None);

    let code = directory.path().join("plain");
    fs::create_dir_all(&code).expect("code");
    fs::write(code.join("sync.rs"), "pub fn sync() {}\n").expect("source");
    let workspace = Workspace::create(
        directory.path().join("Memory").display().to_string(),
        SpacePreset::Project,
        Language::English,
        false,
        Some(code.display().to_string()),
    )
    .expect("create");
    let note = workspace
        .create_object(module_note(&["sync.rs"], None))
        .expect("note");
    let status = workspace
        .project_status()
        .expect("status")
        .expect("project");
    assert!(!status.is_git);
    assert_eq!(status.root_state, ProjectRootState::Ready);
    let refused = workspace
        .mark_verified(note.id)
        .expect_err("no repository to take a commit from");
    assert!(matches!(refused, PlecFailure::InvalidArgument { .. }));
}
