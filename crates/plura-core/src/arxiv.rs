use std::time::Duration;

use quick_xml::Reader;
use quick_xml::escape::resolve_xml_entity;
use quick_xml::events::{BytesStart, Event};

use crate::error::{PluraError, PluraResult};

const QUERY_ENDPOINT: &str = "https://export.arxiv.org/api/query";
const REQUEST_TIMEOUT: Duration = Duration::from_secs(45);
const PDF_SIGNATURE: &[u8] = b"%PDF";

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ArxivEntry {
    pub arxiv_id: String,
    pub title: String,
    pub authors: Vec<String>,
    pub summary: String,
    pub year: Option<i64>,
    pub venue: Option<String>,
    pub category: Option<String>,
}

pub trait ArxivSource: Send + Sync {
    fn metadata_xml(&self, arxiv_id: &str) -> PluraResult<String>;
    fn pdf(&self, arxiv_id: &str) -> PluraResult<Vec<u8>>;
}

pub fn query_url(arxiv_id: &str) -> String {
    format!("{QUERY_ENDPOINT}?id_list={arxiv_id}")
}

pub fn abstract_url(arxiv_id: &str) -> String {
    format!("https://arxiv.org/abs/{arxiv_id}")
}

pub fn pdf_url(arxiv_id: &str) -> String {
    format!("https://arxiv.org/pdf/{arxiv_id}")
}

pub fn attachment_name(arxiv_id: &str) -> String {
    format!("{}.pdf", arxiv_id.replace('/', "_"))
}

pub fn parse_arxiv_reference(reference: &str) -> PluraResult<String> {
    let mut rest = reference.trim();
    for prefix in ["https://", "http://"] {
        rest = strip_prefix_ignoring_case(rest, prefix);
    }
    for host in ["www.arxiv.org/", "export.arxiv.org/", "arxiv.org/"] {
        rest = strip_prefix_ignoring_case(rest, host);
    }
    for prefix in ["abs/", "pdf/", "html/", "arxiv:"] {
        rest = strip_prefix_ignoring_case(rest, prefix);
    }
    rest = rest.split(['?', '#']).next().unwrap_or(rest);
    rest = rest.trim_end_matches('/');
    if rest.len() >= 4 && rest[rest.len() - 4..].eq_ignore_ascii_case(".pdf") {
        rest = &rest[..rest.len() - 4];
    }
    let identifier = strip_version(rest.trim());
    if is_new_style_id(identifier) || is_old_style_id(identifier) {
        Ok(identifier.to_owned())
    } else {
        Err(PluraError::invalid(format!(
            "'{}' is not an arXiv link or identifier, expected something like \
             https://arxiv.org/abs/2301.12345 or 2301.12345",
            reference.trim()
        )))
    }
}

fn strip_prefix_ignoring_case<'a>(text: &'a str, prefix: &str) -> &'a str {
    match text.get(..prefix.len()) {
        Some(head) if head.eq_ignore_ascii_case(prefix) => &text[prefix.len()..],
        _ => text,
    }
}

fn strip_version(identifier: &str) -> &str {
    match identifier.rfind('v') {
        Some(position)
            if position > 0
                && position + 1 < identifier.len()
                && identifier[position + 1..]
                    .chars()
                    .all(|character| character.is_ascii_digit()) =>
        {
            &identifier[..position]
        }
        _ => identifier,
    }
}

fn is_new_style_id(identifier: &str) -> bool {
    let Some((prefix, number)) = identifier.split_once('.') else {
        return false;
    };
    let all_digits = |text: &str| text.chars().all(|character| character.is_ascii_digit());
    prefix.len() == 4 && all_digits(prefix) && (4..=5).contains(&number.len()) && all_digits(number)
}

fn is_old_style_id(identifier: &str) -> bool {
    let Some((archive, number)) = identifier.split_once('/') else {
        return false;
    };
    let archive_is_valid = !archive.is_empty()
        && archive.chars().all(|character| {
            character.is_ascii_alphabetic() || character == '-' || character == '.'
        });
    archive_is_valid
        && number.len() == 7
        && number.chars().all(|character| character.is_ascii_digit())
}

#[derive(Default)]
struct FeedState {
    path: Vec<String>,
    text: String,
    inside_entry: bool,
    finished: bool,
    identifier_url: String,
    published: String,
    entry: ArxivEntry,
}

impl FeedState {
    fn open(&mut self, start: &BytesStart<'_>) {
        let name = start.local_name().as_ref().to_owned();
        if name == "entry" {
            self.inside_entry = true;
        }
        self.read_category(&name, start);
        self.path.push(name);
        self.text.clear();
    }

    fn read_category(&mut self, name: &str, start: &BytesStart<'_>) {
        if self.inside_entry
            && name == "primary_category"
            && let Ok(Some(term)) = start.try_get_attribute("term")
        {
            self.entry.category = Some(term.value.trim().to_owned());
        }
    }

    fn close(&mut self) {
        let Some(name) = self.path.pop() else {
            return;
        };
        if !self.inside_entry {
            return;
        }
        let parent = self.path.last().map(String::as_str);
        let text = collapse_whitespace(&self.text);
        match (parent, name.as_str()) {
            (Some("entry"), "id") => self.identifier_url = text,
            (Some("entry"), "title") => self.entry.title = text,
            (Some("entry"), "summary") => self.entry.summary = text,
            (Some("entry"), "published") => self.published = text,
            (Some("entry"), "journal_ref") => self.entry.venue = Some(text),
            (Some("author"), "name") if !text.is_empty() => self.entry.authors.push(text),
            (_, "entry") => {
                self.inside_entry = false;
                self.finished = true;
            }
            _ => {}
        }
        self.text.clear();
    }
}

fn collapse_whitespace(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub fn parse_arxiv_feed(xml: &str) -> PluraResult<ArxivEntry> {
    let mut reader = Reader::from_str(xml);
    let mut state = FeedState::default();
    while !state.finished {
        match reader.read_event() {
            Ok(Event::Start(start)) => state.open(&start),
            Ok(Event::Empty(start)) => {
                let name = start.local_name().as_ref().to_owned();
                state.read_category(&name, &start);
            }
            Ok(Event::Text(text)) => state.text.push_str(&text),
            Ok(Event::CData(text)) => state.text.push_str(&text),
            Ok(Event::GeneralRef(reference)) => {
                if let Ok(Some(character)) = reference.resolve_char_ref() {
                    state.text.push(character);
                } else if let Some(resolved) = resolve_xml_entity(&reference) {
                    state.text.push_str(resolved);
                }
            }
            Ok(Event::End(_)) => state.close(),
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(error) => {
                return Err(PluraError::Parse(format!(
                    "arXiv response is not valid XML: {error}"
                )));
            }
        }
    }
    finish_entry(state)
}

fn finish_entry(state: FeedState) -> PluraResult<ArxivEntry> {
    if !state.finished || !state.identifier_url.contains("/abs/") {
        return Err(PluraError::not_found(
            "arXiv has no paper with this identifier",
        ));
    }
    let mut entry = state.entry;
    entry.arxiv_id = parse_arxiv_reference(&state.identifier_url)?;
    entry.year = state.published.get(..4).and_then(|year| year.parse().ok());
    entry.venue = entry.venue.filter(|venue| !venue.is_empty());
    if entry.title.is_empty() {
        return Err(PluraError::Parse(
            "arXiv response has no title for this paper".to_owned(),
        ));
    }
    Ok(entry)
}

pub struct HttpArxivSource {
    client: reqwest::blocking::Client,
}

impl HttpArxivSource {
    pub fn new() -> PluraResult<Self> {
        let client = reqwest::blocking::Client::builder()
            .user_agent(concat!("plura/", env!("CARGO_PKG_VERSION")))
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(network_error)?;
        Ok(Self { client })
    }

    fn fetch(&self, url: &str) -> PluraResult<reqwest::blocking::Response> {
        self.client
            .get(url)
            .send()
            .and_then(reqwest::blocking::Response::error_for_status)
            .map_err(network_error)
    }
}

fn network_error(error: reqwest::Error) -> PluraError {
    PluraError::Network(error.to_string())
}

impl ArxivSource for HttpArxivSource {
    fn metadata_xml(&self, arxiv_id: &str) -> PluraResult<String> {
        self.fetch(&query_url(arxiv_id))?
            .text()
            .map_err(network_error)
    }

    fn pdf(&self, arxiv_id: &str) -> PluraResult<Vec<u8>> {
        let bytes = self
            .fetch(&pdf_url(arxiv_id))?
            .bytes()
            .map_err(network_error)?;
        if bytes.starts_with(PDF_SIGNATURE) {
            Ok(bytes.to_vec())
        } else {
            Err(PluraError::Network(
                "arXiv did not return a PDF file for this paper".to_owned(),
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn references_in_every_common_shape_are_understood() {
        let cases = [
            ("2301.12345", "2301.12345"),
            ("2301.12345v2", "2301.12345"),
            ("arXiv:1706.03762v7", "1706.03762"),
            ("https://arxiv.org/abs/1706.03762", "1706.03762"),
            ("http://arxiv.org/abs/1706.03762v5", "1706.03762"),
            ("https://arxiv.org/pdf/1706.03762.pdf", "1706.03762"),
            ("arxiv.org/pdf/1706.03762v3", "1706.03762"),
            ("  https://www.arxiv.org/abs/0704.0001/  ", "0704.0001"),
            (
                "https://arxiv.org/abs/2301.12345?context=cs#refs",
                "2301.12345",
            ),
            ("https://arxiv.org/html/2301.12345v1", "2301.12345"),
            ("hep-th/9901001", "hep-th/9901001"),
            ("https://arxiv.org/abs/math.GT/0309136v2", "math.GT/0309136"),
            ("solv-int/9901001", "solv-int/9901001"),
        ];
        for (reference, expected) in cases {
            assert_eq!(
                parse_arxiv_reference(reference).as_deref(),
                Ok(expected),
                "{reference}"
            );
        }
    }

    #[test]
    fn nonsense_references_are_rejected() {
        for reference in [
            "",
            "hello",
            "https://example.org/abs/1",
            "23.1",
            "2301.123456",
        ] {
            assert!(
                matches!(
                    parse_arxiv_reference(reference),
                    Err(PluraError::InvalidArgument(_))
                ),
                "{reference}"
            );
        }
    }

    #[test]
    fn old_style_identifier_gets_a_safe_attachment_name() {
        assert_eq!(attachment_name("hep-th/9901001"), "hep-th_9901001.pdf");
        assert_eq!(attachment_name("1706.03762"), "1706.03762.pdf");
    }

    #[test]
    fn feed_without_entry_is_not_found() {
        let xml = r#"<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>q</title></feed>"#;
        assert!(matches!(
            parse_arxiv_feed(xml),
            Err(PluraError::NotFound(_))
        ));
    }

    #[test]
    fn error_entry_is_not_found() {
        let xml = r#"<feed xmlns="http://www.w3.org/2005/Atom"><entry>
            <id>http://arxiv.org/api/errors#incorrect_id_format_for_1</id>
            <title>Error</title><summary>incorrect id format for 1</summary>
            </entry></feed>"#;
        assert!(matches!(
            parse_arxiv_feed(xml),
            Err(PluraError::NotFound(_))
        ));
    }

    #[test]
    fn entities_and_line_breaks_are_normalized() {
        let xml = r#"<feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
            <title>feed title is ignored</title>
            <entry>
              <id>http://arxiv.org/abs/2301.12345v3</id>
              <published>2023-01-29T18:00:00Z</published>
              <title>Diversity &amp; Collapse:
                a &#x201C;study&#x201D;</title>
              <summary>  Line one
                line two &lt;x&gt;  </summary>
              <author><name>Ada Lovelace</name></author>
              <author><name>Иван Петров</name><arxiv:affiliation>X</arxiv:affiliation></author>
              <arxiv:journal_ref>NeurIPS 2023</arxiv:journal_ref>
              <arxiv:primary_category term="cs.LG" scheme="http://arxiv.org/schemas/atom"/>
              <link title="pdf" href="http://arxiv.org/pdf/2301.12345v3" rel="related"/>
            </entry>
            <entry><id>http://arxiv.org/abs/9999.99999v1</id><title>second is ignored</title></entry>
        </feed>"#;
        let entry = parse_arxiv_feed(xml).expect("parse");
        assert_eq!(
            entry,
            ArxivEntry {
                arxiv_id: "2301.12345".into(),
                title: "Diversity & Collapse: a \u{201C}study\u{201D}".into(),
                authors: vec!["Ada Lovelace".into(), "Иван Петров".into()],
                summary: "Line one line two <x>".into(),
                year: Some(2023),
                venue: Some("NeurIPS 2023".into()),
                category: Some("cs.LG".into()),
            }
        );
    }

    #[test]
    fn broken_xml_is_a_parse_error() {
        assert!(matches!(
            parse_arxiv_feed("<feed><entry><id>x</wrong></feed>"),
            Err(PluraError::Parse(_))
        ));
    }
}
