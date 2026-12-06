use plura_core::arxiv::HttpArxivSource;
use plura_core::{FieldValue, Language, Workspace};

#[test]
#[ignore = "needs network access to arxiv.org"]
fn live_import_downloads_metadata_and_pdf() {
    let directory = tempfile::tempdir().expect("tempdir");
    let workspace =
        Workspace::open(directory.path().join("Vault"), Language::English).expect("open");
    let source = HttpArxivSource::new().expect("http client");
    let outcome = workspace
        .import_arxiv(&source, "https://arxiv.org/abs/1706.03762")
        .expect("import");
    assert!(outcome.created);
    assert_eq!(outcome.object.title, "Attention Is All You Need");
    assert_eq!(outcome.object.fields["year"], FieldValue::Integer(2017));
    let with_pdf = workspace
        .download_pdf(&source, &outcome.object.id)
        .expect("pdf");
    let pdf = with_pdf.fields["pdf"].as_text().expect("pdf path");
    let size = std::fs::metadata(workspace.absolute_path(pdf))
        .expect("pdf file")
        .len();
    assert!(size > 100_000, "pdf is only {size} bytes");
}
