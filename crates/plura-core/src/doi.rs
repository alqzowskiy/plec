use std::time::Duration;

use serde_json::Value;

use crate::error::{PluraError, PluraResult};

const RESOLVER: &str = "https://doi.org/";
const METADATA_FORMAT: &str = "application/vnd.citationstyles.csl+json";
const REQUEST_TIMEOUT: Duration = Duration::from_secs(45);
const ARXIV_DOI_PREFIX: &str = "10.48550/arxiv.";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DoiEntry {
    pub doi: String,
    pub title: String,
    pub authors: Vec<String>,
    pub year: Option<i64>,
    pub venue: Option<String>,
    pub url: String,
    pub summary: Option<String>,
}

pub trait DoiSource: Send + Sync {
    fn metadata_json(&self, doi: &str) -> PluraResult<String>;
}

pub fn doi_url(doi: &str) -> String {
    format!("{RESOLVER}{doi}")
}

fn strip_prefix_ignoring_case<'a>(text: &'a str, prefix: &str) -> &'a str {
    match text.get(..prefix.len()) {
        Some(head) if head.eq_ignore_ascii_case(prefix) => &text[prefix.len()..],
        _ => text,
    }
}

pub fn looks_like_doi(reference: &str) -> bool {
    parse_doi_reference(reference).is_ok()
}

pub fn parse_doi_reference(reference: &str) -> PluraResult<String> {
    let mut rest = reference.trim();
    for prefix in ["https://", "http://"] {
        rest = strip_prefix_ignoring_case(rest, prefix);
    }
    for host in ["dx.doi.org/", "www.doi.org/", "doi.org/"] {
        rest = strip_prefix_ignoring_case(rest, host);
    }
    rest = strip_prefix_ignoring_case(rest, "doi:").trim_start();
    let rest = rest.trim_end_matches(['.', ',', ';', ')', ']', '"', '\'']);
    let malformed = || {
        PluraError::invalid(format!(
            "'{}' is not a DOI, expected something like 10.1234/abcd",
            reference.trim()
        ))
    };
    let (registrant, suffix) = rest.split_once('/').ok_or_else(malformed)?;
    let number = registrant.strip_prefix("10.").ok_or_else(malformed)?;
    let registrant_is_valid = (4..=9).contains(&number.len())
        && number
            .split('.')
            .all(|part| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit()));
    if !registrant_is_valid || suffix.is_empty() || suffix.chars().any(char::is_whitespace) {
        return Err(malformed());
    }
    Ok(rest.to_owned())
}

pub fn arxiv_id_of_doi(doi: &str) -> Option<&str> {
    let head = doi.get(..ARXIV_DOI_PREFIX.len())?;
    head.eq_ignore_ascii_case(ARXIV_DOI_PREFIX)
        .then(|| &doi[ARXIV_DOI_PREFIX.len()..])
        .filter(|id| !id.is_empty())
}

fn first_text(value: &Value) -> Option<String> {
    let text = match value {
        Value::String(text) => Some(text.as_str()),
        Value::Array(items) => items.iter().find_map(Value::as_str),
        _ => None,
    }?;
    let cleaned = plain_text(text);
    (!cleaned.is_empty()).then_some(cleaned)
}

fn plain_text(marked_up: &str) -> String {
    let mut text = String::with_capacity(marked_up.len());
    let mut inside_tag = false;
    for character in marked_up.chars() {
        match character {
            '<' => {
                inside_tag = true;
                text.push(' ');
            }
            '>' if inside_tag => inside_tag = false,
            _ if inside_tag => {}
            other => text.push(other),
        }
    }
    let decoded = text
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&#39;", "'")
        .replace("&nbsp;", " ")
        .replace("&amp;", "&");
    decoded.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn author_name(author: &Value) -> Option<String> {
    let part = |key: &str| {
        author
            .get(key)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|text| !text.is_empty())
    };
    match (part("given"), part("family")) {
        (Some(given), Some(family)) => Some(format!("{given} {family}")),
        (None, Some(family)) => Some(family.to_owned()),
        (Some(given), None) => Some(given.to_owned()),
        (None, None) => part("literal").or_else(|| part("name")).map(str::to_owned),
    }
}

fn year_of(message: &Value) -> Option<i64> {
    [
        "issued",
        "published",
        "published-print",
        "published-online",
        "created",
    ]
    .into_iter()
    .find_map(|key| {
        message
            .get(key)?
            .get("date-parts")?
            .get(0)?
            .get(0)?
            .as_i64()
    })
}

pub fn parse_doi_metadata(json: &str, requested_doi: &str) -> PluraResult<DoiEntry> {
    let parsed: Value = serde_json::from_str(json)
        .map_err(|error| PluraError::Parse(format!("unreadable DOI metadata: {error}")))?;
    let message = parsed.get("message").unwrap_or(&parsed);
    let title = message
        .get("title")
        .and_then(first_text)
        .ok_or_else(|| PluraError::Parse("the DOI metadata has no title".to_owned()))?;
    let doi = message
        .get("DOI")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|doi| !doi.is_empty())
        .unwrap_or(requested_doi)
        .to_owned();
    let authors = message
        .get("author")
        .and_then(Value::as_array)
        .map(|authors| authors.iter().filter_map(author_name).collect())
        .unwrap_or_default();
    let venue = ["container-title", "event", "publisher"]
        .into_iter()
        .find_map(|key| {
            let value = message.get(key)?;
            first_text(value.get("name").unwrap_or(value))
        });
    Ok(DoiEntry {
        url: doi_url(&doi),
        doi,
        title,
        authors,
        year: year_of(message),
        venue,
        summary: message.get("abstract").and_then(first_text),
    })
}

pub struct HttpDoiSource {
    client: reqwest::blocking::Client,
}

impl HttpDoiSource {
    pub fn new() -> PluraResult<Self> {
        let client = reqwest::blocking::Client::builder()
            .user_agent(concat!("plura/", env!("CARGO_PKG_VERSION")))
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|error| PluraError::Network(error.to_string()))?;
        Ok(Self { client })
    }
}

impl DoiSource for HttpDoiSource {
    fn metadata_json(&self, doi: &str) -> PluraResult<String> {
        let response = self
            .client
            .get(doi_url(doi))
            .header(reqwest::header::ACCEPT, METADATA_FORMAT)
            .send()
            .map_err(|error| PluraError::Network(error.to_string()))?;
        if response.status() == reqwest::StatusCode::NOT_FOUND {
            return Err(PluraError::not_found(format!("DOI '{doi}'")));
        }
        response
            .error_for_status()
            .and_then(reqwest::blocking::Response::text)
            .map_err(|error| PluraError::Network(error.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CROSSREF_STYLE: &str = r#"{
        "DOI": "10.1145/3613904.3642731",
        "title": "Homogenization Effects of <i>Large</i> Language Models &amp; Ideation",
        "author": [
            {"given": "Barrett R.", "family": "Anderson"},
            {"family": "Shah", "given": "Jash Hemant"},
            {"literal": "The Research Collective"}
        ],
        "issued": {"date-parts": [[2024, 6, 23]]},
        "container-title": "Creativity and Cognition",
        "abstract": "<jats:p>Large language models are now used   widely.</jats:p>"
    }"#;

    #[test]
    fn references_are_reduced_to_the_bare_doi() {
        for reference in [
            "10.1145/3613904.3642731",
            " https://doi.org/10.1145/3613904.3642731 ",
            "http://dx.doi.org/10.1145/3613904.3642731",
            "doi:10.1145/3613904.3642731",
            "DOI: 10.1145/3613904.3642731.",
            "(https://doi.org/10.1145/3613904.3642731)",
        ] {
            assert_eq!(
                parse_doi_reference(reference.trim_start_matches('(')).as_deref(),
                Ok("10.1145/3613904.3642731"),
                "{reference}"
            );
        }
        assert_eq!(
            parse_doi_reference("10.1000/xyz(2020)12:3<45").as_deref(),
            Ok("10.1000/xyz(2020)12:3<45")
        );
    }

    #[test]
    fn other_text_is_not_a_doi() {
        for reference in [
            "",
            "1706.03762",
            "https://arxiv.org/abs/1706.03762",
            "10.1145",
            "10.12/short",
            "10.abcd/efg",
            "10.1145/with space",
            "11.1145/abc",
        ] {
            assert!(!looks_like_doi(reference), "{reference}");
        }
    }

    #[test]
    fn arxiv_dois_point_back_to_arxiv() {
        assert_eq!(
            arxiv_id_of_doi("10.48550/arXiv.1706.03762"),
            Some("1706.03762")
        );
        assert_eq!(
            arxiv_id_of_doi("10.48550/ARXIV.2401.01234"),
            Some("2401.01234")
        );
        assert_eq!(arxiv_id_of_doi("10.1145/3613904.3642731"), None);
        assert_eq!(arxiv_id_of_doi("10.48550/arXiv."), None);
    }

    #[test]
    fn metadata_is_read_from_citation_json() {
        let entry = parse_doi_metadata(CROSSREF_STYLE, "10.1145/3613904.3642731").expect("parse");
        assert_eq!(
            entry.title,
            "Homogenization Effects of Large Language Models & Ideation"
        );
        assert_eq!(
            entry.authors,
            vec![
                "Barrett R. Anderson",
                "Jash Hemant Shah",
                "The Research Collective"
            ]
        );
        assert_eq!(entry.year, Some(2024));
        assert_eq!(entry.venue.as_deref(), Some("Creativity and Cognition"));
        assert_eq!(entry.url, "https://doi.org/10.1145/3613904.3642731");
        assert_eq!(
            entry.summary.as_deref(),
            Some("Large language models are now used widely.")
        );
    }

    #[test]
    fn wrapped_and_sparse_metadata_is_accepted() {
        let wrapped = r#"{"status":"ok","message":{"title":["A dataset"],"published":{"date-parts":[[2021]]},"publisher":"Zenodo"}}"#;
        let entry = parse_doi_metadata(wrapped, "10.5281/zenodo.1234").expect("parse");
        assert_eq!(entry.doi, "10.5281/zenodo.1234");
        assert_eq!(entry.title, "A dataset");
        assert!(entry.authors.is_empty());
        assert_eq!(entry.year, Some(2021));
        assert_eq!(entry.venue.as_deref(), Some("Zenodo"));
        assert_eq!(entry.summary, None);

        assert_eq!(
            parse_doi_metadata("{}", "10.1/x").map_err(|error| error.code()),
            Err("parse_error")
        );
        assert_eq!(
            parse_doi_metadata("<html>", "10.1/x").map_err(|error| error.code()),
            Err("parse_error")
        );
    }
}
