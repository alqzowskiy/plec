use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use plec_core::arxiv::ArxivSource;
use plec_core::doi::DoiSource;
use plec_core::{FieldValue, Language, ObjectDraft, ObjectType, PlecError, PlecResult, Workspace};
use tempfile::TempDir;

const ARXIV_FIXTURE: &str = include_str!("fixtures/arxiv_1706.03762.xml");
const DOI_FIXTURE: &str = r#"{
    "DOI": "10.1145/3635636.3656204",
    "title": "Homogenization Effects of Large Language Models on Human Creative Ideation",
    "author": [{"given": "Barrett R.", "family": "Anderson"}, {"given": "Max", "family": "Kreminski"}],
    "issued": {"date-parts": [[2024, 6, 23]]},
    "container-title": "Creativity and Cognition",
    "abstract": "<jats:p>Different users produce less distinct ideas.</jats:p>"
}"#;

fn open_vault() -> (TempDir, Arc<Workspace>) {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open_with_starter_data(directory.path().join("Vault"), Language::English, true)
            .expect("open");
    (directory, workspace)
}

struct Sources {
    arxiv_requests: AtomicUsize,
    doi_requests: AtomicUsize,
}

impl Sources {
    fn new() -> Self {
        Self {
            arxiv_requests: AtomicUsize::new(0),
            doi_requests: AtomicUsize::new(0),
        }
    }
}

impl ArxivSource for Sources {
    fn metadata_xml(&self, arxiv_id: &str) -> PlecResult<String> {
        assert_eq!(arxiv_id, "1706.03762");
        self.arxiv_requests.fetch_add(1, Ordering::SeqCst);
        Ok(ARXIV_FIXTURE.to_owned())
    }

    fn pdf(&self, _arxiv_id: &str) -> PlecResult<Vec<u8>> {
        Err(PlecError::Network("not used".to_owned()))
    }
}

impl DoiSource for Sources {
    fn metadata_json(&self, doi: &str) -> PlecResult<String> {
        self.doi_requests.fetch_add(1, Ordering::SeqCst);
        if doi == "10.1145/3635636.3656204" {
            Ok(DOI_FIXTURE.to_owned())
        } else {
            Err(PlecError::not_found(format!("DOI '{doi}'")))
        }
    }
}

#[test]
fn doi_import_creates_a_paper_once() {
    let (_directory, workspace) = open_vault();
    let sources = Sources::new();
    let first = workspace
        .import_doi(&sources, "https://doi.org/10.1145/3635636.3656204")
        .expect("import");
    assert!(first.created);
    let paper = &first.object;
    assert_eq!(paper.object_type, ObjectType::Paper);
    assert_eq!(
        paper.title,
        "Homogenization Effects of Large Language Models on Human Creative Ideation"
    );
    assert_eq!(
        paper.fields["authors"],
        FieldValue::List(vec!["Barrett R. Anderson".into(), "Max Kreminski".into()])
    );
    assert_eq!(paper.fields["year"], FieldValue::Integer(2024));
    assert_eq!(
        paper.fields["venue"].as_text(),
        Some("Creativity and Cognition")
    );
    assert_eq!(
        paper.fields["doi"].as_text(),
        Some("10.1145/3635636.3656204")
    );
    assert_eq!(
        paper.fields["url"].as_text(),
        Some("https://doi.org/10.1145/3635636.3656204")
    );
    assert_eq!(
        paper.fields["abstract"].as_text(),
        Some("Different users produce less distinct ideas.")
    );
    assert_eq!(paper.fields["status"].as_text(), Some("to_read"));

    let again = workspace
        .import_doi(&sources, "DOI:10.1145/3635636.3656204")
        .expect("import again");
    assert!(!again.created);
    assert_eq!(again.object.id, paper.id);
    assert_eq!(sources.doi_requests.load(Ordering::SeqCst), 1);

    let missing = workspace
        .import_doi(&sources, "10.1234/nothing")
        .expect_err("unknown doi");
    assert_eq!(missing.code(), "not_found");
    let malformed = workspace
        .import_doi(&sources, "not a doi")
        .expect_err("malformed");
    assert_eq!(malformed.code(), "invalid_argument");
}

#[test]
fn any_reference_goes_to_the_right_source() {
    let (_directory, workspace) = open_vault();
    let sources = Sources::new();
    let by_doi = workspace
        .import_reference(&sources, &sources, "10.1145/3635636.3656204")
        .expect("doi");
    assert!(by_doi.created);
    let by_arxiv = workspace
        .import_reference(&sources, &sources, "https://arxiv.org/abs/1706.03762")
        .expect("arxiv");
    assert!(by_arxiv.created);
    assert_eq!(by_arxiv.object.title, "Attention Is All You Need");
    let by_arxiv_doi = workspace
        .import_reference(
            &sources,
            &sources,
            "https://doi.org/10.48550/arXiv.1706.03762",
        )
        .expect("arxiv doi");
    assert!(!by_arxiv_doi.created);
    assert_eq!(by_arxiv_doi.object.id, by_arxiv.object.id);
    assert_eq!(sources.arxiv_requests.load(Ordering::SeqCst), 1);
    assert_eq!(sources.doi_requests.load(Ordering::SeqCst), 1);

    let nonsense = workspace
        .import_reference(&sources, &sources, "a note to self")
        .expect_err("nonsense");
    assert_eq!(nonsense.code(), "invalid_argument");
    assert!(
        nonsense
            .to_string()
            .contains("neither an arXiv reference nor a DOI")
    );
}

#[test]
fn bibtex_import_skips_what_is_already_there() {
    let (_directory, workspace) = open_vault();
    let sources = Sources::new();
    let from_arxiv = workspace
        .import_arxiv(&sources, "1706.03762")
        .expect("arxiv");
    workspace
        .create_object(ObjectDraft::titled(ObjectType::Paper, "Known By Title"))
        .expect("paper");

    let library = r#"
@article{vaswani2017, title = {Attention Is All You Need}, eprint = {1706.03762}, archivePrefix = {arXiv}}
@article{known, title = {known by   title}, year = {2020}}
@inproceedings{fresh, title = {A Fresh Paper}, author = {Lovelace, Ada and Alan Turing},
  booktitle = {Proceedings of Tests}, year = {2021}, doi = {10.1000/Fresh.1}}
@misc{untitled, author = {Nobody}}
"#;
    let import = workspace.import_bibtex(library).expect("import");
    assert_eq!(import.created.len(), 1);
    assert_eq!(import.existing.len(), 2);
    assert_eq!(import.failed.len(), 1);
    assert_eq!(import.failed[0].key, "untitled");
    assert_eq!(import.existing[0].id, from_arxiv.object.id);

    let fresh = workspace.get_object(&import.created[0].id).expect("fresh");
    assert_eq!(fresh.title, "A Fresh Paper");
    assert_eq!(
        fresh.fields["authors"],
        FieldValue::List(vec!["Ada Lovelace".into(), "Alan Turing".into()])
    );
    assert_eq!(
        fresh.fields["venue"].as_text(),
        Some("Proceedings of Tests")
    );
    assert_eq!(fresh.fields["doi"].as_text(), Some("10.1000/Fresh.1"));
    assert_eq!(
        fresh.fields["url"].as_text(),
        Some("https://doi.org/10.1000/Fresh.1")
    );

    let second = workspace.import_bibtex(library).expect("second import");
    assert!(second.created.is_empty());
    assert_eq!(second.existing.len(), 3);

    let by_doi = workspace
        .import_doi(&sources, "10.1000/fresh.1")
        .expect("same doi in another case");
    assert!(!by_doi.created);

    let nothing = workspace
        .import_bibtex("no entries here")
        .expect_err("empty");
    assert_eq!(nothing.code(), "invalid_argument");
}

#[test]
fn papers_are_exported_as_bibtex_and_citations() {
    let (_directory, workspace) = open_vault();
    let sources = Sources::new();
    let attention = workspace
        .import_arxiv(&sources, "1706.03762")
        .expect("arxiv");
    let homogenization = workspace
        .import_doi(&sources, "10.1145/3635636.3656204")
        .expect("doi");
    let idea = workspace
        .create_object(ObjectDraft::titled(ObjectType::Idea, "Not a paper"))
        .expect("idea");

    let everything = workspace.export_bibtex(None).expect("export");
    let attention_at = everything.find("Attention Is All You Need").expect("first");
    let homogenization_at = everything.find("Homogenization Effects").expect("second");
    assert!(attention_at < homogenization_at);
    assert!(everything.contains("eprint = {1706.03762}"));
    assert!(everything.contains("doi = {10.1145/3635636.3656204}"));
    assert!(everything.contains("author = {Anderson, Barrett R. and Kreminski, Max}"));
    assert!(everything.contains("journal = {Creativity and Cognition}"));
    assert_eq!(everything.matches("\n@").count() + 1, 2);

    let one = workspace
        .export_bibtex(Some(std::slice::from_ref(&homogenization.object.id)))
        .expect("one");
    assert!(one.starts_with("@article{anderson2024homogenization,"));
    assert!(!one.contains("Attention"));

    let reimported = workspace.import_bibtex(&everything).expect("round trip");
    assert!(reimported.created.is_empty());
    assert_eq!(reimported.existing.len(), 2);

    let citation = workspace.citation(&attention.object.id).expect("citation");
    assert!(citation.starts_with("Ashish Vaswani et al. (2017). Attention Is All You Need."));
    assert!(citation.ends_with("https://arxiv.org/abs/1706.03762"));

    let refused = workspace.citation(&idea.id).expect_err("not a paper");
    assert_eq!(refused.code(), "invalid_argument");
    assert!(workspace.export_bibtex(Some(&[idea.id])).is_err());
}

#[test]
fn the_whole_space_is_exported_as_one_page() {
    let (_directory, workspace) = open_vault();
    let sources = Sources::new();
    let paper = workspace
        .import_arxiv(&sources, "1706.03762")
        .expect("arxiv");
    let mut concept = ObjectDraft::titled(ObjectType::Concept, "Self attention");
    concept.body = "Introduced in [[Attention Is All You Need]].".to_owned();
    workspace.create_object(concept).expect("concept");

    let html = workspace
        .export_html("My thesis", Language::English)
        .expect("export");
    assert!(html.contains("<title>My thesis</title>"));
    assert!(html.contains("Attention Is All You Need"));
    assert!(html.contains(&format!("href=\"#o-{}\"", paper.object.id)));
    assert!(html.contains("<h3>Pipeline</h3>"));
    assert!(html.contains("<h3>Hypothesis</h3>"));
    assert!(html.contains("AI Homogenization"));
    let russian = workspace
        .export_html("Диплом", Language::Russian)
        .expect("export");
    assert!(russian.contains("<title>Диплом</title>"));
    assert!(russian.contains("Направления"));
}

#[test]
fn attachments_get_safe_unique_names() {
    let (_directory, workspace) = open_vault();
    let first = workspace
        .save_attachment("/tmp/My: figure?.PNG", b"one")
        .expect("first");
    assert_eq!(first, "Attachments/My figure.png");
    let second = workspace
        .save_attachment("My: figure?.png", b"two")
        .expect("second");
    assert_eq!(second, "Attachments/My figure 2.png");
    assert_eq!(
        std::fs::read(workspace.absolute_path(&first)).expect("read"),
        b"one"
    );
    assert_eq!(
        std::fs::read(workspace.absolute_path(&second)).expect("read"),
        b"two"
    );
    let nameless = workspace.save_attachment(".png", b"x").expect("nameless");
    assert_eq!(nameless, "Attachments/attachment.png");
    for (name, bytes) in [
        ("no extension", &b"x"[..]),
        ("empty.png", &b""[..]),
        ("bad.p/ng", &b"x"[..]),
    ] {
        assert_eq!(
            workspace
                .save_attachment(name, bytes)
                .map_err(|error| error.code()),
            Err("invalid_argument"),
            "{name}"
        );
    }
}
