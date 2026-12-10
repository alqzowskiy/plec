use std::fs;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use plec_core::arxiv::{ArxivSource, DownloadProgress};
use plec_core::{
    FieldValue, Language, ObjectDetail, ObjectDraft, ObjectType, PlecError, PlecResult, Workspace,
};
use tempfile::TempDir;

const PDF_BYTES: &[u8] = b"%PDF-1.7 fixture";
const ARXIV_ID: &str = "1706.03762";

fn open_vault() -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open(directory.path().join("Vault"), Language::English).expect("open");
    (directory, workspace)
}

fn object(
    workspace: &Workspace,
    object_type: ObjectType,
    title: &str,
    fields: &[(&str, &str)],
) -> ObjectDetail {
    let mut draft = ObjectDraft::titled(object_type, title);
    for (name, value) in fields {
        draft
            .fields
            .insert((*name).to_owned(), FieldValue::Text((*value).to_owned()));
    }
    workspace.create_object(draft).expect("create")
}

fn arxiv_paper(workspace: &Workspace) -> ObjectDetail {
    object(
        workspace,
        ObjectType::Paper,
        "Attention Is All You Need",
        &[("arxiv_id", ARXIV_ID)],
    )
}

fn pdf_field(detail: &ObjectDetail) -> Option<&str> {
    detail.fields.get("pdf").and_then(FieldValue::as_text)
}

fn attachments(workspace: &Workspace) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(workspace.absolute_path("Attachments"))
        .expect("attachments folder")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| !name.starts_with('.'))
        .collect();
    names.sort();
    names
}

struct CountingSource {
    requests: AtomicUsize,
    failure: Option<String>,
}

impl CountingSource {
    fn answering() -> Self {
        Self {
            requests: AtomicUsize::new(0),
            failure: None,
        }
    }

    fn failing(message: &str) -> Self {
        Self {
            requests: AtomicUsize::new(0),
            failure: Some(message.to_owned()),
        }
    }

    fn requests(&self) -> usize {
        self.requests.load(Ordering::SeqCst)
    }
}

impl ArxivSource for CountingSource {
    fn metadata_xml(&self, _arxiv_id: &str) -> PlecResult<String> {
        Err(PlecError::Network("not used".to_owned()))
    }

    fn pdf(&self, arxiv_id: &str) -> PlecResult<Vec<u8>> {
        assert_eq!(arxiv_id, ARXIV_ID);
        self.requests.fetch_add(1, Ordering::SeqCst);
        match &self.failure {
            Some(message) => Err(PlecError::Network(message.clone())),
            None => Ok(PDF_BYTES.to_vec()),
        }
    }
}

#[test]
fn only_an_arxiv_paper_without_its_file_needs_a_download() {
    let (_directory, workspace) = open_vault();
    let paper = arxiv_paper(&workspace);
    let plain = object(&workspace, ObjectType::Paper, "A book chapter", &[]);
    let concept = object(&workspace, ObjectType::Concept, "Attention", &[]);

    assert!(workspace.needs_pdf_download(&paper.id).expect("paper"));
    assert!(!workspace.needs_pdf_download(&plain.id).expect("plain"));
    assert!(!workspace.needs_pdf_download(&concept.id).expect("concept"));
    assert_eq!(
        workspace
            .needs_pdf_download("no such id")
            .expect_err("unknown")
            .code(),
        "not_found"
    );

    workspace
        .download_pdf(&CountingSource::answering(), &paper.id)
        .expect("download");
    assert!(!workspace.needs_pdf_download(&paper.id).expect("after"));
}

#[test]
fn a_pdf_that_is_already_there_is_kept_and_not_fetched_again() {
    let (_directory, workspace) = open_vault();
    let paper = arxiv_paper(&workspace);
    let attached = workspace
        .attach_pdf(&paper.id, "My annotated copy.pdf", PDF_BYTES)
        .expect("attach");
    assert_eq!(
        pdf_field(&attached),
        Some("Attachments/My annotated copy.pdf")
    );
    assert!(!workspace.needs_pdf_download(&paper.id).expect("needs"));

    let source = CountingSource::answering();
    let after = workspace
        .download_pdf(&source, &paper.id)
        .expect("download");

    assert_eq!(source.requests(), 0);
    assert_eq!(pdf_field(&after), Some("Attachments/My annotated copy.pdf"));
    assert_eq!(attachments(&workspace), ["My annotated copy.pdf"]);
}

#[test]
fn a_pdf_whose_file_is_gone_is_downloaded_again() {
    let (_directory, workspace) = open_vault();
    let paper = object(
        &workspace,
        ObjectType::Paper,
        "Attention Is All You Need",
        &[
            ("arxiv_id", ARXIV_ID),
            ("pdf", "Attachments/moved away.pdf"),
        ],
    );
    assert!(workspace.needs_pdf_download(&paper.id).expect("needs"));

    let source = CountingSource::answering();
    let after = workspace
        .download_pdf(&source, &paper.id)
        .expect("download");

    assert_eq!(source.requests(), 1);
    assert_eq!(pdf_field(&after), Some("Attachments/1706.03762.pdf"));
    assert_eq!(
        fs::read(workspace.absolute_path("Attachments/1706.03762.pdf")).expect("file"),
        PDF_BYTES
    );
}

#[test]
fn download_progress_is_reported_up_to_the_full_size() {
    let (_directory, workspace) = open_vault();
    let paper = arxiv_paper(&workspace);
    let seen: Mutex<Vec<DownloadProgress>> = Mutex::new(Vec::new());

    workspace
        .download_pdf_reporting(&CountingSource::answering(), &paper.id, &|progress| {
            seen.lock().expect("lock").push(progress);
        })
        .expect("download");

    let seen = seen.into_inner().expect("lock");
    let size = PDF_BYTES.len() as u64;
    assert_eq!(
        seen.last(),
        Some(&DownloadProgress {
            received: size,
            total: Some(size),
        })
    );
}

#[test]
fn a_failed_download_leaves_the_paper_as_it_was() {
    let (_directory, workspace) = open_vault();
    let paper = arxiv_paper(&workspace);

    let error = workspace
        .download_pdf(&CountingSource::failing("arXiv is unreachable"), &paper.id)
        .expect_err("offline");

    assert_eq!(error.code(), "network_error");
    let after = workspace.get_object(&paper.id).expect("paper");
    assert_eq!(pdf_field(&after), None);
    assert_eq!(after.revision, paper.revision);
    assert!(attachments(&workspace).is_empty());
    assert!(workspace.needs_pdf_download(&paper.id).expect("needs"));
}

#[test]
fn an_attached_pdf_is_copied_into_attachments() {
    let (_directory, workspace) = open_vault();
    let paper = object(&workspace, ObjectType::Paper, "A book chapter", &[]);

    let first = workspace
        .attach_pdf(
            &paper.id,
            "/Users/someone/Downloads/Chapter 3.PDF",
            PDF_BYTES,
        )
        .expect("attach");
    assert_eq!(pdf_field(&first), Some("Attachments/Chapter 3.pdf"));
    assert_eq!(
        fs::read(workspace.absolute_path("Attachments/Chapter 3.pdf")).expect("file"),
        PDF_BYTES
    );

    let leading_whitespace = [b"\r\n".as_slice(), PDF_BYTES].concat();
    let second = workspace
        .attach_pdf(&paper.id, "Chapter 3.pdf", &leading_whitespace)
        .expect("attach again");
    assert_eq!(pdf_field(&second), Some("Attachments/Chapter 3 2.pdf"));

    let unnamed = workspace
        .attach_pdf(&paper.id, "", PDF_BYTES)
        .expect("attach unnamed");
    assert_eq!(pdf_field(&unnamed), Some("Attachments/A book chapter.pdf"));
}

#[test]
fn only_pdf_files_can_be_attached_and_only_to_papers() {
    let (_directory, workspace) = open_vault();
    let paper = object(&workspace, ObjectType::Paper, "A book chapter", &[]);
    let idea = object(&workspace, ObjectType::Idea, "An idea", &[]);

    let not_pdf = workspace
        .attach_pdf(&paper.id, "notes.pdf", b"<html>not a pdf</html>")
        .expect_err("html");
    assert_eq!(not_pdf.code(), "invalid_argument");
    let empty = workspace
        .attach_pdf(&paper.id, "empty.pdf", b"")
        .expect_err("empty");
    assert_eq!(empty.code(), "invalid_argument");
    let wrong_type = workspace
        .attach_pdf(&idea.id, "idea.pdf", PDF_BYTES)
        .expect_err("idea");
    assert_eq!(wrong_type.code(), "invalid_argument");

    assert!(attachments(&workspace).is_empty());
    assert_eq!(
        pdf_field(&workspace.get_object(&paper.id).expect("paper")),
        None
    );
}
