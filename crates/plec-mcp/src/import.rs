use plec_core::arxiv::ArxivSource;
use plec_core::{PlecResult, Workspace};
use serde_json::{Value, json};

use crate::render::{error_json, saved_json};

pub fn import_arxiv_answer(
    workspace: &Workspace,
    source: &dyn ArxivSource,
    reference: &str,
    download_pdf: bool,
) -> PlecResult<Value> {
    let outcome = workspace.import_arxiv(source, reference)?;
    let mut answer = json!({
        "created": outcome.created,
        "object": saved_json(&outcome.object),
    });
    if download_pdf {
        match workspace.download_pdf(source, &outcome.object.id) {
            Ok(detail) => answer["object"] = saved_json(&detail),
            Err(error) => answer["pdf_error"] = error_json(&error)["error"].clone(),
        }
    }
    Ok(answer)
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use plec_core::{Language, PlecError};
    use tempfile::TempDir;

    use super::*;

    const FEED: &str = r#"<feed xmlns="http://www.w3.org/2005/Atom">
        <entry>
          <id>http://arxiv.org/abs/1706.03762v7</id>
          <published>2017-06-12T17:57:34Z</published>
          <title>Attention Is All You Need</title>
          <summary>The dominant sequence transduction models.</summary>
          <author><name>Ashish Vaswani</name></author>
        </entry>
    </feed>"#;

    struct FakeArxiv {
        pdf_requests: AtomicUsize,
        offline_for_pdf: bool,
    }

    impl FakeArxiv {
        fn new(offline_for_pdf: bool) -> Self {
            Self {
                pdf_requests: AtomicUsize::new(0),
                offline_for_pdf,
            }
        }
    }

    impl ArxivSource for FakeArxiv {
        fn metadata_xml(&self, _arxiv_id: &str) -> PlecResult<String> {
            Ok(FEED.to_owned())
        }

        fn pdf(&self, _arxiv_id: &str) -> PlecResult<Vec<u8>> {
            self.pdf_requests.fetch_add(1, Ordering::SeqCst);
            if self.offline_for_pdf {
                Err(PlecError::Network("arXiv is unreachable".to_owned()))
            } else {
                Ok(b"%PDF-1.7 fake".to_vec())
            }
        }
    }

    fn open_vault() -> (TempDir, Arc<Workspace>) {
        let directory = tempfile::tempdir().expect("tempdir");
        let workspace =
            Workspace::open(directory.path().join("Vault"), Language::English).expect("open");
        (directory, workspace)
    }

    #[test]
    fn the_pdf_is_left_alone_unless_asked_for() {
        let (_directory, workspace) = open_vault();
        let source = FakeArxiv::new(false);

        let answer = import_arxiv_answer(&workspace, &source, "1706.03762", false).expect("import");

        assert_eq!(answer["created"], true);
        assert!(answer["object"]["fields"].get("pdf").is_none());
        assert!(answer.get("pdf_error").is_none());
        assert_eq!(source.pdf_requests.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn the_pdf_is_downloaded_when_asked_for_and_only_once() {
        let (_directory, workspace) = open_vault();
        let source = FakeArxiv::new(false);

        let answer = import_arxiv_answer(&workspace, &source, "1706.03762", true).expect("import");
        assert_eq!(
            answer["object"]["fields"]["pdf"],
            "Attachments/1706.03762.pdf"
        );
        let again = import_arxiv_answer(&workspace, &source, "arXiv:1706.03762", true)
            .expect("import again");

        assert_eq!(again["created"], false);
        assert_eq!(
            again["object"]["fields"]["pdf"],
            "Attachments/1706.03762.pdf"
        );
        assert_eq!(source.pdf_requests.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_failed_download_still_returns_the_imported_paper() {
        let (_directory, workspace) = open_vault();
        let source = FakeArxiv::new(true);

        let answer = import_arxiv_answer(&workspace, &source, "1706.03762", true).expect("import");

        assert_eq!(answer["created"], true);
        assert_eq!(answer["object"]["title"], "Attention Is All You Need");
        assert!(answer["object"]["fields"].get("pdf").is_none());
        assert_eq!(answer["pdf_error"]["code"], "network_error");
        assert_eq!(workspace.counts().expect("counts").papers, 1);
    }
}
