use std::collections::BTreeMap;

use crate::model::{FieldValue, ObjectDocument};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BibEntry {
    pub entry_type: String,
    pub key: String,
    pub fields: BTreeMap<String, String>,
}

impl BibEntry {
    pub fn field(&self, name: &str) -> Option<&str> {
        self.fields
            .get(name)
            .map(String::as_str)
            .filter(|value| !value.is_empty())
    }

    pub fn title(&self) -> Option<&str> {
        self.field("title")
    }

    pub fn authors(&self) -> Vec<String> {
        self.fields
            .get("author")
            .map(|authors| split_names(authors))
            .unwrap_or_default()
    }

    pub fn year(&self) -> Option<i64> {
        ["year", "date"].into_iter().find_map(|name| {
            let digits: String = self
                .field(name)?
                .chars()
                .skip_while(|character| !character.is_ascii_digit())
                .take_while(char::is_ascii_digit)
                .collect();
            (digits.len() == 4).then(|| digits.parse().ok()).flatten()
        })
    }

    pub fn venue(&self) -> Option<&str> {
        [
            "journal",
            "journaltitle",
            "booktitle",
            "howpublished",
            "publisher",
            "school",
        ]
        .into_iter()
        .find_map(|name| self.field(name))
    }

    pub fn arxiv_id(&self) -> Option<&str> {
        let is_arxiv = ["archiveprefix", "eprinttype"]
            .into_iter()
            .filter_map(|name| self.field(name))
            .any(|value| value.eq_ignore_ascii_case("arxiv"));
        let eprint = self.field("eprint")?;
        let looks_like_arxiv = eprint
            .bytes()
            .next()
            .is_some_and(|first| first.is_ascii_digit())
            && eprint.contains('.');
        (is_arxiv || looks_like_arxiv).then_some(eprint)
    }
}

struct Scanner<'a> {
    text: &'a str,
    position: usize,
}

impl<'a> Scanner<'a> {
    fn peek(&self) -> Option<char> {
        self.text[self.position..].chars().next()
    }

    fn bump(&mut self) -> Option<char> {
        let character = self.peek()?;
        self.position += character.len_utf8();
        Some(character)
    }

    fn skip_whitespace(&mut self) {
        while self.peek().is_some_and(char::is_whitespace) {
            self.bump();
        }
    }

    fn take_while(&mut self, keep: impl Fn(char) -> bool) -> &'a str {
        let start = self.position;
        while self.peek().is_some_and(&keep) {
            self.bump();
        }
        &self.text[start..self.position]
    }

    fn skip_to_next_entry(&mut self) -> bool {
        match self.text[self.position..].find('@') {
            Some(offset) => {
                self.position += offset + 1;
                true
            }
            None => {
                self.position = self.text.len();
                false
            }
        }
    }

    fn braced(&mut self) -> Option<String> {
        let mut depth = 1usize;
        let mut content = String::new();
        loop {
            let character = self.bump()?;
            match character {
                '\\' => {
                    content.push(character);
                    if let Some(escaped) = self.bump() {
                        content.push(escaped);
                    }
                }
                '{' => {
                    depth += 1;
                    content.push(character);
                }
                '}' => {
                    depth -= 1;
                    if depth == 0 {
                        return Some(content);
                    }
                    content.push(character);
                }
                other => content.push(other),
            }
        }
    }

    fn quoted(&mut self) -> Option<String> {
        let mut depth = 0usize;
        let mut content = String::new();
        loop {
            let character = self.bump()?;
            match character {
                '\\' => {
                    content.push(character);
                    if let Some(escaped) = self.bump() {
                        content.push(escaped);
                    }
                }
                '{' => {
                    depth += 1;
                    content.push(character);
                }
                '}' => {
                    depth = depth.saturating_sub(1);
                    content.push(character);
                }
                '"' if depth == 0 => return Some(content),
                other => content.push(other),
            }
        }
    }

    fn value(&mut self, macros: &BTreeMap<String, String>) -> Option<String> {
        let mut value = String::new();
        loop {
            self.skip_whitespace();
            let piece = match self.peek()? {
                '{' => {
                    self.bump();
                    self.braced()?
                }
                '"' => {
                    self.bump();
                    self.quoted()?
                }
                _ => {
                    let word = self.take_while(|character| {
                        !character.is_whitespace() && !matches!(character, ',' | '}' | ')' | '#')
                    });
                    if word.is_empty() {
                        return None;
                    }
                    macros
                        .get(&word.to_lowercase())
                        .cloned()
                        .unwrap_or_else(|| word.to_owned())
                }
            };
            value.push_str(&piece);
            self.skip_whitespace();
            if self.peek() == Some('#') {
                self.bump();
            } else {
                return Some(value);
            }
        }
    }
}

fn is_name_character(character: char) -> bool {
    !character.is_whitespace()
        && !matches!(character, '{' | '}' | '(' | ')' | ',' | '=' | '"' | '#')
}

pub fn parse_bibtex(text: &str) -> Vec<BibEntry> {
    let mut scanner = Scanner { text, position: 0 };
    let mut macros: BTreeMap<String, String> = BTreeMap::new();
    let mut entries = Vec::new();
    while scanner.skip_to_next_entry() {
        let entry_type = scanner
            .take_while(|character| character.is_ascii_alphabetic())
            .to_lowercase();
        scanner.skip_whitespace();
        if entry_type.is_empty() || !matches!(scanner.peek(), Some('{' | '(')) {
            continue;
        }
        scanner.bump();
        if matches!(entry_type.as_str(), "comment" | "preamble") {
            continue;
        }
        if entry_type == "string" {
            scanner.skip_whitespace();
            let name = scanner.take_while(is_name_character).to_lowercase();
            scanner.skip_whitespace();
            if scanner.peek() == Some('=') {
                scanner.bump();
                if let Some(value) = scanner.value(&macros) {
                    macros.insert(name, value);
                }
            }
            continue;
        }
        scanner.skip_whitespace();
        let key = scanner
            .take_while(|character| {
                !matches!(character, ',' | '}' | ')') && !character.is_whitespace()
            })
            .to_owned();
        let mut fields = BTreeMap::new();
        loop {
            scanner.skip_whitespace();
            match scanner.peek() {
                Some(',') => {
                    scanner.bump();
                }
                Some('}' | ')') => {
                    scanner.bump();
                    break;
                }
                None => break,
                Some(_) => {
                    let name = scanner.take_while(is_name_character).to_lowercase();
                    scanner.skip_whitespace();
                    if name.is_empty() || scanner.peek() != Some('=') {
                        break;
                    }
                    scanner.bump();
                    match scanner.value(&macros) {
                        Some(value) => {
                            fields.entry(name).or_insert_with(|| clean_value(&value));
                        }
                        None => break,
                    }
                }
            }
        }
        if !fields.is_empty() {
            entries.push(BibEntry {
                entry_type,
                key,
                fields,
            });
        }
    }
    entries
}

fn accented(command: char, letter: char) -> Option<char> {
    let table: &[(char, &str, &str)] = &[
        ('"', "aeiouyAEIOU", "äëïöüÿÄËÏÖÜ"),
        ('\'', "aeiouycnszAEIOUCNSZ", "áéíóúýćńśźÁÉÍÓÚĆŃŚŹ"),
        ('`', "aeiouAEIOU", "àèìòùÀÈÌÒÙ"),
        ('^', "aeiouAEIOU", "âêîôûÂÊÎÔÛ"),
        ('~', "anoANO", "ãñõÃÑÕ"),
        ('c', "csCS", "çşÇŞ"),
        ('v', "cszrenCSZREN", "čšžřěňČŠŽŘĚŇ"),
        ('u', "agAG", "ăğĂĞ"),
        ('H', "ouOU", "őűŐŰ"),
        ('k', "aeAE", "ąęĄĘ"),
        ('r', "aA", "åÅ"),
        ('.', "zZ", "żŻ"),
    ];
    table.iter().find_map(|(accent, plain, marked)| {
        if *accent != command {
            return None;
        }
        let index = plain.chars().position(|candidate| candidate == letter)?;
        marked.chars().nth(index)
    })
}

fn named_symbol(name: &str) -> Option<&'static str> {
    Some(match name {
        "ss" => "ß",
        "o" => "ø",
        "O" => "Ø",
        "aa" => "å",
        "AA" => "Å",
        "ae" => "æ",
        "AE" => "Æ",
        "oe" => "œ",
        "OE" => "Œ",
        "l" => "ł",
        "L" => "Ł",
        "i" => "ı",
        "textendash" => "\u{2013}",
        "textquotesingle" => "'",
        _ => return None,
    })
}

pub fn clean_value(raw: &str) -> String {
    let characters: Vec<char> = raw.chars().collect();
    let mut cleaned = String::with_capacity(raw.len());
    let mut index = 0;
    while index < characters.len() {
        let character = characters[index];
        index += 1;
        match character {
            '{' | '}' => {}
            '~' => cleaned.push(' '),
            '\\' => {
                let Some(&command) = characters.get(index) else {
                    break;
                };
                if command.is_ascii_alphabetic() {
                    let start = index;
                    while characters.get(index).is_some_and(char::is_ascii_alphabetic) {
                        index += 1;
                    }
                    let name: String = characters[start..index].iter().collect();
                    let mut argument = index;
                    while characters
                        .get(argument)
                        .is_some_and(|next| matches!(next, ' ' | '{'))
                    {
                        argument += 1;
                    }
                    let accent = (name.chars().count() == 1)
                        .then(|| {
                            characters
                                .get(argument)
                                .and_then(|letter| accented(command, *letter))
                        })
                        .flatten();
                    if let Some(letter) = accent {
                        cleaned.push(letter);
                        index = argument + 1;
                    } else if let Some(symbol) = named_symbol(&name) {
                        cleaned.push_str(symbol);
                        if characters.get(index) == Some(&' ') {
                            index += 1;
                        }
                    }
                } else {
                    index += 1;
                    let mut argument = index;
                    while characters.get(argument) == Some(&'{') {
                        argument += 1;
                    }
                    match characters
                        .get(argument)
                        .and_then(|letter| accented(command, *letter))
                    {
                        Some(letter) => {
                            cleaned.push(letter);
                            index = argument + 1;
                        }
                        None if matches!(command, '&' | '%' | '_' | '#' | '$' | '{' | '}') => {
                            cleaned.push(command);
                        }
                        None => {}
                    }
                }
            }
            other => cleaned.push(other),
        }
    }
    cleaned
        .replace("---", "\u{2013}")
        .replace("--", "\u{2013}")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn split_names(authors: &str) -> Vec<String> {
    authors
        .split(" and ")
        .map(str::trim)
        .filter(|name| !name.is_empty() && !name.eq_ignore_ascii_case("others"))
        .map(|name| {
            let parts: Vec<&str> = name.split(',').map(str::trim).collect();
            match parts.as_slice() {
                [family, given] if !given.is_empty() => format!("{given} {family}"),
                [family, suffix, given] if !given.is_empty() => {
                    format!("{given} {family} {suffix}")
                }
                _ => name.to_owned(),
            }
        })
        .collect()
}

fn family_first(name: &str) -> String {
    if name.contains(',') {
        return name.to_owned();
    }
    match name.rsplit_once(' ') {
        Some((given, family)) => format!("{family}, {given}"),
        None => name.to_owned(),
    }
}

fn family_name(name: &str) -> &str {
    match name.split_once(',') {
        Some((family, _)) => family.trim(),
        None => name.rsplit(' ').next().unwrap_or(name),
    }
}

fn escaped(value: &str) -> String {
    let mut text = String::with_capacity(value.len());
    for character in value.chars() {
        if matches!(character, '&' | '%' | '#' | '_' | '$') {
            text.push('\\');
        }
        if !matches!(character, '{' | '}') {
            text.push(character);
        }
    }
    text
}

fn ascii_letters(text: &str) -> String {
    text.chars()
        .filter(char::is_ascii_alphanumeric)
        .map(|character| character.to_ascii_lowercase())
        .collect()
}

const SKIPPED_TITLE_WORDS: &[&str] = &[
    "a", "an", "the", "on", "of", "in", "for", "to", "and", "with", "towards", "toward", "is",
    "are",
];

pub fn cite_key(document: &ObjectDocument) -> String {
    let family = document
        .list_field("authors")
        .first()
        .map(|author| ascii_letters(family_name(author)))
        .unwrap_or_default();
    let year = document
        .integer_field("year")
        .map(|year| year.to_string())
        .unwrap_or_default();
    let word = document
        .title
        .split(|character: char| !character.is_alphanumeric())
        .map(ascii_letters)
        .find(|word| !word.is_empty() && !SKIPPED_TITLE_WORDS.contains(&word.as_str()))
        .unwrap_or_default();
    let key = format!("{family}{year}{word}");
    if key.is_empty() {
        "paper".to_owned()
    } else {
        key
    }
}

fn unique_key(base: String, taken: &mut Vec<String>) -> String {
    let mut candidate = base.clone();
    let mut attempt = 0usize;
    while taken.contains(&candidate) {
        candidate = match u8::try_from(attempt).ok().filter(|letter| *letter < 26) {
            Some(letter) => format!("{base}{}", char::from(b'a' + letter)),
            None => format!("{base}{attempt}"),
        };
        attempt += 1;
    }
    taken.push(candidate.clone());
    candidate
}

fn is_preprint_venue(venue: &str) -> bool {
    venue.to_lowercase().starts_with("arxiv")
}

pub fn render_bibtex(documents: &[ObjectDocument]) -> String {
    let mut taken: Vec<String> = Vec::new();
    let mut output = String::new();
    for document in documents {
        let key = unique_key(cite_key(document), &mut taken);
        let venue = document
            .text_field("venue")
            .filter(|venue| !venue.is_empty() && !is_preprint_venue(venue));
        let mut lines: Vec<(&str, String)> = vec![("title", escaped(&document.title))];
        let authors = document.list_field("authors");
        if !authors.is_empty() {
            let names: Vec<String> = authors.iter().map(|name| family_first(name)).collect();
            lines.push(("author", escaped(&names.join(" and "))));
        }
        if let Some(year) = document.integer_field("year") {
            lines.push(("year", year.to_string()));
        }
        if let Some(venue) = venue {
            lines.push(("journal", escaped(venue)));
        }
        if let Some(doi) = document.text_field("doi").filter(|doi| !doi.is_empty()) {
            lines.push(("doi", doi.to_owned()));
        }
        if let Some(arxiv_id) = document.text_field("arxiv_id").filter(|id| !id.is_empty()) {
            lines.push(("eprint", arxiv_id.to_owned()));
            lines.push(("archivePrefix", "arXiv".to_owned()));
        }
        if let Some(url) = document.text_field("url").filter(|url| !url.is_empty()) {
            lines.push(("url", url.to_owned()));
        }
        let entry_type = if venue.is_some() { "article" } else { "misc" };
        output.push_str(&format!("@{entry_type}{{{key},\n"));
        for (name, value) in lines {
            output.push_str(&format!("  {name} = {{{value}}},\n"));
        }
        output.push_str("}\n\n");
    }
    output.truncate(output.trim_end().len());
    if !output.is_empty() {
        output.push('\n');
    }
    output
}

pub fn citation_text(document: &ObjectDocument) -> String {
    let authors = document.list_field("authors");
    let mut citation = match authors {
        [] => String::new(),
        [only] => only.clone(),
        [first, second] => format!("{first} and {second}"),
        [first, second, third] => format!("{first}, {second} and {third}"),
        [first, ..] => format!("{first} et al."),
    };
    if let Some(year) = document.integer_field("year") {
        if !citation.is_empty() {
            citation.push(' ');
        }
        citation.push_str(&format!("({year})"));
    }
    if !citation.is_empty() {
        citation.push_str(". ");
    }
    citation.push_str(document.title.trim_end_matches('.'));
    citation.push('.');
    for name in ["venue", "url"] {
        if let Some(FieldValue::Text(value)) = document.fields.get(name)
            && !value.is_empty()
        {
            citation.push(' ');
            citation.push_str(value.trim_end_matches('.'));
            if name == "venue" {
                citation.push('.');
            }
        }
    }
    citation
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{FieldMap, ObjectType};

    const SAMPLE: &str = r#"
@comment{ignored = {yes}}
@string{neurips = "Advances in Neural Information Processing Systems"}
Some stray text between entries.
@inproceedings{vaswani2017attention,
  title     = {Attention Is {All} You Need},
  author    = {Vaswani, Ashish and Shazeer, Noam and {\L}ukasz Kaiser and others},
  booktitle = neurips,
  year      = 2017,
  eprint    = {1706.03762},
  archivePrefix = {arXiv},
  url = "https://arxiv.org/abs/1706.03762"
}

@article(muller2020,
  title = "Sch{\"o}ne Gr\"u\ss e: Ma\~nana \& more -- caf\'e",
  author = "M{\"u}ller, J{\'e}r{\^o}me and de la Cruz, Jr, Ana",
  journal = "Journal of " # "Tests",
  date = {2020-05-01},
  doi = {10.1000/XYZ.123},
  abstract = {Line one
      line two.},
)

@misc{broken, title = {Never closed
"#;

    fn paper(
        title: &str,
        authors: &[&str],
        year: Option<i64>,
        extra: &[(&str, &str)],
    ) -> ObjectDocument {
        let mut fields = FieldMap::new();
        fields.insert(
            "authors".into(),
            FieldValue::List(authors.iter().map(|author| (*author).to_owned()).collect()),
        );
        if let Some(year) = year {
            fields.insert("year".into(), FieldValue::Integer(year));
        }
        for (name, value) in extra {
            fields.insert((*name).into(), FieldValue::Text((*value).to_owned()));
        }
        ObjectDocument {
            id: "id".into(),
            object_type: ObjectType::Paper,
            title: title.into(),
            tags: Vec::new(),
            created: String::new(),
            updated: String::new(),
            relations: Vec::new(),
            fields,
            extra: serde_yaml::Mapping::new(),
            body: String::new(),
        }
    }

    #[test]
    fn entries_are_read_with_macros_braces_and_concatenation() {
        let entries = parse_bibtex(SAMPLE);
        assert_eq!(entries.len(), 2);

        let first = &entries[0];
        assert_eq!(first.entry_type, "inproceedings");
        assert_eq!(first.key, "vaswani2017attention");
        assert_eq!(first.title(), Some("Attention Is All You Need"));
        assert_eq!(
            first.authors(),
            vec!["Ashish Vaswani", "Noam Shazeer", "Łukasz Kaiser"]
        );
        assert_eq!(first.year(), Some(2017));
        assert_eq!(
            first.venue(),
            Some("Advances in Neural Information Processing Systems")
        );
        assert_eq!(first.arxiv_id(), Some("1706.03762"));
        assert_eq!(first.field("url"), Some("https://arxiv.org/abs/1706.03762"));

        let second = &entries[1];
        assert_eq!(second.entry_type, "article");
        assert_eq!(
            second.title(),
            Some("Schöne Grüße: Mañana & more \u{2013} café")
        );
        assert_eq!(second.authors(), vec!["Jérôme Müller", "Ana de la Cruz Jr"]);
        assert_eq!(second.venue(), Some("Journal of Tests"));
        assert_eq!(second.year(), Some(2020));
        assert_eq!(second.field("doi"), Some("10.1000/XYZ.123"));
        assert_eq!(second.field("abstract"), Some("Line one line two."));
        assert_eq!(second.arxiv_id(), None);
    }

    #[test]
    fn text_without_entries_gives_nothing() {
        assert!(parse_bibtex("").is_empty());
        assert!(parse_bibtex("just an email@example.org in prose").is_empty());
        assert!(parse_bibtex("@article{key}").is_empty());
    }

    #[test]
    fn papers_are_written_as_entries_with_unique_keys() {
        let documents = vec![
            paper(
                "Attention Is All You Need",
                &["Ashish Vaswani", "Noam Shazeer"],
                Some(2017),
                &[
                    ("venue", "arXiv"),
                    ("arxiv_id", "1706.03762"),
                    ("url", "https://arxiv.org/abs/1706.03762"),
                ],
            ),
            paper(
                "Attention & Memory: 50% of_it",
                &["Ada Vaswani"],
                Some(2017),
                &[("venue", "Journal of Tests"), ("doi", "10.1000/xyz_1")],
            ),
            paper("The Untitled", &[], None, &[]),
        ];
        let rendered = render_bibtex(&documents);
        assert_eq!(
            rendered,
            "@misc{vaswani2017attention,\n  title = {Attention Is All You Need},\n  author = {Vaswani, Ashish and Shazeer, Noam},\n  year = {2017},\n  eprint = {1706.03762},\n  archivePrefix = {arXiv},\n  url = {https://arxiv.org/abs/1706.03762},\n}\n\n@article{vaswani2017attentiona,\n  title = {Attention \\& Memory: 50\\% of\\_it},\n  author = {Vaswani, Ada},\n  year = {2017},\n  journal = {Journal of Tests},\n  doi = {10.1000/xyz_1},\n}\n\n@misc{untitled,\n  title = {The Untitled},\n}\n"
        );
        let read_back = parse_bibtex(&rendered);
        assert_eq!(read_back.len(), 3);
        assert_eq!(read_back[1].title(), Some("Attention & Memory: 50% of_it"));
        assert_eq!(
            read_back[0].authors(),
            vec!["Ashish Vaswani", "Noam Shazeer"]
        );
        assert_eq!(render_bibtex(&[]), "");
    }

    #[test]
    fn citations_shorten_long_author_lists() {
        let one = paper(
            "A title.",
            &["Ada Lovelace"],
            Some(1843),
            &[("venue", "Notes")],
        );
        assert_eq!(citation_text(&one), "Ada Lovelace (1843). A title. Notes.");
        let three = paper("T", &["A B", "C D", "E F"], None, &[]);
        assert_eq!(citation_text(&three), "A B, C D and E F. T.");
        let many = paper(
            "Attention Is All You Need",
            &["Ashish Vaswani", "B", "C", "D"],
            Some(2017),
            &[
                ("venue", "NeurIPS"),
                ("url", "https://arxiv.org/abs/1706.03762"),
            ],
        );
        assert_eq!(
            citation_text(&many),
            "Ashish Vaswani et al. (2017). Attention Is All You Need. NeurIPS. https://arxiv.org/abs/1706.03762"
        );
        let bare = paper("Only a title", &[], None, &[]);
        assert_eq!(citation_text(&bare), "Only a title.");
    }
}
