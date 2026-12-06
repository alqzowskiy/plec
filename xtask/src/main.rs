mod comments;

use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use comments::{comment_lines, syntax_for};

const EXCLUDED_PREFIXES: [&str; 1] = ["apps/macos/Generated/"];
const EXCLUDED_FILES: [&str; 1] = ["Cargo.lock"];

fn main() -> ExitCode {
    let mut arguments = std::env::args().skip(1);
    match arguments.next().as_deref() {
        Some("no-comments") => {
            let root = arguments
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(workspace_root);
            check_no_comments(&root)
        }
        Some("release-notes") => match arguments.next() {
            Some(version) => print_release_notes(&workspace_root(), &version),
            None => usage(),
        },
        _ => usage(),
    }
}

fn usage() -> ExitCode {
    eprintln!("usage: cargo xtask no-comments [repository-root]");
    eprintln!("       cargo xtask release-notes <version>");
    ExitCode::from(2)
}

fn print_release_notes(root: &Path, version: &str) -> ExitCode {
    let changelog = match std::fs::read_to_string(root.join("CHANGELOG.md")) {
        Ok(changelog) => changelog,
        Err(error) => {
            eprintln!("cannot read CHANGELOG.md: {error}");
            return ExitCode::from(2);
        }
    };
    match plura_core::changelog::release_notes_for(&changelog, version) {
        Some(notes) => {
            print!("{notes}");
            ExitCode::SUCCESS
        }
        None => {
            eprintln!("CHANGELOG.md has no entry for version {version}");
            ExitCode::FAILURE
        }
    }
}

fn workspace_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."))
}

fn check_no_comments(root: &Path) -> ExitCode {
    let files = match repository_files(root) {
        Ok(files) => files,
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(2);
        }
    };
    let mut checked_files = 0usize;
    let mut violations = 0usize;
    for relative in files.iter().filter(|relative| !is_excluded(relative)) {
        let Some(syntax) = syntax_for(Path::new(relative)) else {
            continue;
        };
        let Ok(source) = std::fs::read_to_string(root.join(relative)) else {
            continue;
        };
        checked_files += 1;
        let source_lines: Vec<&str> = source.lines().collect();
        for line in comment_lines(&source, syntax) {
            violations += 1;
            let excerpt = source_lines.get(line - 1).map_or("", |text| text.trim());
            println!("{relative}:{line}: {excerpt}");
        }
    }
    if violations == 0 {
        println!("no comments found in {checked_files} files");
        ExitCode::SUCCESS
    } else {
        eprintln!("{violations} comment(s) found, the codebase must stay comment-free");
        ExitCode::FAILURE
    }
}

fn repository_files(root: &Path) -> Result<Vec<String>, String> {
    let output = Command::new("git")
        .arg("-C")
        .arg(root)
        .args([
            "ls-files",
            "-z",
            "--cached",
            "--others",
            "--exclude-standard",
        ])
        .output()
        .map_err(|error| format!("failed to run git: {error}"))?;
    if !output.status.success() {
        return Err(format!(
            "git ls-files failed: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&output.stdout)
        .split('\0')
        .filter(|path| !path.is_empty())
        .map(str::to_owned)
        .collect())
}

fn is_excluded(relative: &str) -> bool {
    EXCLUDED_FILES.contains(&relative)
        || EXCLUDED_PREFIXES
            .iter()
            .any(|prefix| relative.starts_with(prefix))
}
