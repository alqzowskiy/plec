use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Syntax {
    Rust,
    Swift,
    CFamily,
    Hash,
    Markup,
}

pub fn syntax_for(path: &Path) -> Option<Syntax> {
    let file_name = path.file_name()?.to_str()?;
    if matches!(file_name, ".gitignore" | ".gitattributes" | ".editorconfig") {
        return Some(Syntax::Hash);
    }
    match path.extension()?.to_str()? {
        "rs" => Some(Syntax::Rust),
        "swift" => Some(Syntax::Swift),
        "c" | "h" | "m" | "mm" | "cs" | "js" | "ts" | "kt" => Some(Syntax::CFamily),
        "toml" | "yml" | "yaml" | "sh" | "bash" | "zsh" | "py" | "rb" => Some(Syntax::Hash),
        "plist" | "entitlements" | "xml" | "svg" | "html" | "xaml" | "xcprivacy" => {
            Some(Syntax::Markup)
        }
        _ => None,
    }
}

pub fn comment_lines(source: &str, syntax: Syntax) -> Vec<usize> {
    match syntax {
        Syntax::Hash => hash_comment_lines(source),
        Syntax::Markup => markup_comment_lines(source),
        Syntax::Rust | Syntax::Swift | Syntax::CFamily => SlashScanner::new(source, syntax).scan(),
    }
}

fn hash_comment_lines(source: &str) -> Vec<usize> {
    source
        .lines()
        .enumerate()
        .filter(|(index, line)| !(*index == 0 && line.starts_with("#!")))
        .filter(|(_, line)| line_has_hash_comment(line))
        .map(|(index, _)| index + 1)
        .collect()
}

fn line_has_hash_comment(line: &str) -> bool {
    let mut open_quote: Option<char> = None;
    let mut previous: Option<char> = None;
    let mut escaped = false;
    for current in line.chars() {
        if escaped {
            escaped = false;
            previous = Some(current);
            continue;
        }
        match open_quote {
            Some('"') if current == '\\' => escaped = true,
            Some(quote) if current == quote => open_quote = None,
            Some(_) => {}
            None if current == '\\' => escaped = true,
            None if current == '"' || current == '\'' => open_quote = Some(current),
            None if current == '#' && previous.is_none_or(char::is_whitespace) => return true,
            None => {}
        }
        previous = Some(current);
    }
    false
}

fn markup_comment_lines(source: &str) -> Vec<usize> {
    source
        .lines()
        .enumerate()
        .filter(|(_, line)| line.contains("<!--"))
        .map(|(index, _)| index + 1)
        .collect()
}

struct SlashScanner {
    characters: Vec<char>,
    position: usize,
    line: usize,
    syntax: Syntax,
    found: Vec<usize>,
}

impl SlashScanner {
    fn new(source: &str, syntax: Syntax) -> Self {
        Self {
            characters: source.chars().collect(),
            position: 0,
            line: 1,
            syntax,
            found: Vec::new(),
        }
    }

    fn scan(mut self) -> Vec<usize> {
        while let Some(current) = self.peek(0) {
            self.scan_code(current);
        }
        self.found.dedup();
        self.found
    }

    fn peek(&self, offset: usize) -> Option<char> {
        self.characters.get(self.position + offset).copied()
    }

    fn advance(&mut self) -> Option<char> {
        let current = self.peek(0)?;
        self.position += 1;
        if current == '\n' {
            self.line += 1;
        }
        Some(current)
    }

    fn advance_by(&mut self, count: usize) {
        for _ in 0..count {
            self.advance();
        }
    }

    fn scan_code(&mut self, current: char) {
        match current {
            '/' if self.peek(1) == Some('/') => self.skip_line_comment(),
            '/' if self.peek(1) == Some('*') => self.skip_block_comment(),
            '"' => self.skip_quoted(0, false),
            '#' if self.syntax == Syntax::Swift => self.skip_swift_hash(),
            '\'' => self.skip_single_quote(),
            _ if current.is_alphabetic() || current == '_' => self.skip_identifier(),
            _ => {
                self.advance();
            }
        }
    }

    fn skip_line_comment(&mut self) {
        self.found.push(self.line);
        while self.peek(0).is_some_and(|current| current != '\n') {
            self.advance();
        }
    }

    fn skip_block_comment(&mut self) {
        self.found.push(self.line);
        self.advance_by(2);
        let mut depth = 1usize;
        while depth > 0 {
            match (self.peek(0), self.peek(1)) {
                (None, _) => return,
                (Some('/'), Some('*')) => {
                    depth += 1;
                    self.advance_by(2);
                }
                (Some('*'), Some('/')) => {
                    depth -= 1;
                    self.advance_by(2);
                }
                _ => {
                    self.advance();
                }
            }
        }
    }

    fn count_hashes(&self, offset: usize) -> usize {
        (offset..)
            .take_while(|index| self.peek(*index) == Some('#'))
            .count()
    }

    fn skip_quoted(&mut self, hashes: usize, raw: bool) {
        let multiline =
            self.syntax == Syntax::Swift && self.peek(1) == Some('"') && self.peek(2) == Some('"');
        let quote_length = if multiline { 3 } else { 1 };
        self.advance_by(quote_length);
        while let Some(current) = self.peek(0) {
            if self.closes_quoted(quote_length, hashes) {
                self.advance_by(quote_length + hashes);
                return;
            }
            if current == '\\' && self.starts_interpolation(hashes, raw) {
                self.advance_by(1 + hashes);
                self.skip_interpolation();
            } else if current == '\\' && !raw {
                self.advance_by(2);
            } else {
                self.advance();
            }
        }
    }

    fn closes_quoted(&self, quote_length: usize, hashes: usize) -> bool {
        (0..quote_length).all(|index| self.peek(index) == Some('"'))
            && self.count_hashes(quote_length) >= hashes
    }

    fn starts_interpolation(&self, hashes: usize, raw: bool) -> bool {
        if self.syntax != Syntax::Swift {
            return false;
        }
        let expected_hashes = if raw { hashes } else { 0 };
        self.count_hashes(1) == expected_hashes && self.peek(1 + expected_hashes) == Some('(')
    }

    fn skip_interpolation(&mut self) {
        self.advance();
        let mut depth = 1usize;
        while depth > 0 {
            match self.peek(0) {
                None => return,
                Some('(') => {
                    depth += 1;
                    self.advance();
                }
                Some(')') => {
                    depth -= 1;
                    self.advance();
                }
                Some('"') => self.skip_quoted(0, false),
                Some('#') => self.skip_swift_hash(),
                Some(_) => {
                    self.advance();
                }
            }
        }
    }

    fn skip_swift_hash(&mut self) {
        let hashes = self.count_hashes(0);
        if self.peek(hashes) == Some('"') {
            self.advance_by(hashes);
            self.skip_quoted(hashes, true);
        } else {
            self.advance();
        }
    }

    fn skip_single_quote(&mut self) {
        match self.syntax {
            Syntax::Rust => self.skip_rust_single_quote(),
            Syntax::CFamily => self.skip_character_literal(),
            _ => {
                self.advance();
            }
        }
    }

    fn skip_rust_single_quote(&mut self) {
        if self.peek(1) == Some('\\') {
            self.advance_by(3);
            self.skip_character_literal_tail();
        } else if self.peek(2) == Some('\'') {
            self.advance_by(3);
        } else {
            self.advance();
        }
    }

    fn skip_character_literal(&mut self) {
        self.advance();
        self.skip_character_literal_tail();
    }

    fn skip_character_literal_tail(&mut self) {
        while let Some(current) = self.peek(0) {
            match current {
                '\n' => return,
                '\'' => {
                    self.advance();
                    return;
                }
                '\\' => self.advance_by(2),
                _ => {
                    self.advance();
                }
            }
        }
    }

    fn skip_identifier(&mut self) {
        let start = self.position;
        while self
            .peek(0)
            .is_some_and(|current| current.is_alphanumeric() || current == '_')
        {
            self.advance();
        }
        if self.syntax != Syntax::Rust {
            return;
        }
        let identifier: String = self.characters[start..self.position].iter().collect();
        if !matches!(identifier.as_str(), "r" | "br" | "cr") {
            return;
        }
        let hashes = self.count_hashes(0);
        if self.peek(hashes) == Some('"') {
            self.advance_by(hashes);
            self.skip_quoted(hashes, true);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{Syntax, comment_lines, syntax_for};
    use std::path::Path;

    fn slashes() -> String {
        "/".repeat(2)
    }

    fn block_open() -> String {
        ["/", "*"].concat()
    }

    fn block_close() -> String {
        ["*", "/"].concat()
    }

    #[test]
    fn rust_line_comment_is_reported() {
        let source = format!("fn main() {{}}\n{} note\nfn other() {{}}\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![2]);
    }

    #[test]
    fn rust_doc_comment_is_reported() {
        let source = format!("{}/ documented\nfn main() {{}}\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![1]);
    }

    #[test]
    fn rust_block_comment_is_reported_once_at_its_first_line() {
        let source = format!(
            "let a = 1;\n{} first\nsecond {}\nlet b = 2;\n",
            block_open(),
            block_close()
        );
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![2]);
    }

    #[test]
    fn rust_trailing_comment_is_reported() {
        let source = format!("let a = 1; {} trailing\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![1]);
    }

    #[test]
    fn rust_url_inside_string_is_not_a_comment() {
        let source = "let url = \"https://export.arxiv.org/api/query\";\n";
        assert!(comment_lines(source, Syntax::Rust).is_empty());
    }

    #[test]
    fn rust_escaped_quote_does_not_end_string() {
        let source = "let text = \"quote \\\" then https://example.org\";\n";
        assert!(comment_lines(source, Syntax::Rust).is_empty());
    }

    #[test]
    fn rust_raw_string_is_not_a_comment() {
        let source = "let text = r#\"say \"hi\" at https://example.org\"#;\nlet next = 1;\n";
        assert!(comment_lines(source, Syntax::Rust).is_empty());
    }

    #[test]
    fn rust_comment_after_raw_string_is_reported() {
        let source = format!("let text = r\"a\\\";\n{} note\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![2]);
    }

    #[test]
    fn rust_quote_character_literal_does_not_open_string() {
        let source = format!("let quote = '\"';\n{} note\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![2]);
    }

    #[test]
    fn rust_escaped_character_literal_is_skipped() {
        let source = format!("let quote = '\\'';\nlet slash = '/';\n{} note\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![3]);
    }

    #[test]
    fn rust_lifetimes_do_not_confuse_scanner() {
        let source = format!(
            "fn pick<'a>(text: &'a str) -> &'a str {{ text }}\n{} note\n",
            slashes()
        );
        assert_eq!(comment_lines(&source, Syntax::Rust), vec![2]);
    }

    #[test]
    fn rust_division_is_not_a_comment() {
        let source = "let half = total / 2;\n";
        assert!(comment_lines(source, Syntax::Rust).is_empty());
    }

    #[test]
    fn swift_line_comment_is_reported() {
        let source = format!("import SwiftUI\n{} note\n", slashes());
        assert_eq!(comment_lines(&source, Syntax::Swift), vec![2]);
    }

    #[test]
    fn swift_multiline_string_is_not_a_comment() {
        let source = "let text = \"\"\"\nhttps://example.org\n\"quoted\"\n\"\"\"\nlet next = 1\n";
        assert!(comment_lines(source, Syntax::Swift).is_empty());
    }

    #[test]
    fn swift_interpolation_with_nested_string_is_not_a_comment() {
        let source = "let text = \"\\(flag ? \"https://a.example\" : \"b\") end\"\n";
        assert!(comment_lines(source, Syntax::Swift).is_empty());
    }

    #[test]
    fn swift_raw_string_is_not_a_comment() {
        let source = "let text = #\"a \"quoted\" https://example.org\"#\nlet next = 1\n";
        assert!(comment_lines(source, Syntax::Swift).is_empty());
    }

    #[test]
    fn swift_comment_after_strings_is_reported() {
        let source = format!(
            "let a = \"\\(b[\"key\"]!)\"\nlet c = #\"raw\"#\n{} note\n",
            slashes()
        );
        assert_eq!(comment_lines(&source, Syntax::Swift), vec![3]);
    }

    #[test]
    fn swift_compiler_directive_is_not_a_comment() {
        let source = "#if os(macOS)\nimport AppKit\n#endif\n";
        assert!(comment_lines(source, Syntax::Swift).is_empty());
    }

    #[test]
    fn hash_comment_is_reported() {
        let source = "name = \"plura\"\n# note\nversion = \"1\"\n";
        assert_eq!(comment_lines(source, Syntax::Hash), vec![2]);
    }

    #[test]
    fn trailing_hash_comment_is_reported() {
        let source = "name = \"plura\" # note\n";
        assert_eq!(comment_lines(source, Syntax::Hash), vec![1]);
    }

    #[test]
    fn hash_inside_quotes_is_not_a_comment() {
        let source = "title = \"issue #12\"\nother = 'a # b'\n";
        assert!(comment_lines(source, Syntax::Hash).is_empty());
    }

    #[test]
    fn shell_parameter_hash_is_not_a_comment() {
        let source = "count=$#\nlength=${#name}\ntrimmed=${name#prefix}\n";
        assert!(comment_lines(source, Syntax::Hash).is_empty());
    }

    #[test]
    fn shebang_on_first_line_is_allowed() {
        let source = "#!/bin/sh\nset -eu\n";
        assert!(comment_lines(source, Syntax::Hash).is_empty());
    }

    #[test]
    fn shebang_on_later_line_is_reported() {
        let source = "set -eu\n#!/bin/sh\n";
        assert_eq!(comment_lines(source, Syntax::Hash), vec![2]);
    }

    #[test]
    fn markup_comment_is_reported() {
        let source = "<plist>\n<!-- note -->\n</plist>\n";
        assert_eq!(comment_lines(source, Syntax::Markup), vec![2]);
    }

    #[test]
    fn syntax_is_detected_from_path() {
        assert_eq!(syntax_for(Path::new("src/lib.rs")), Some(Syntax::Rust));
        assert_eq!(syntax_for(Path::new("App.swift")), Some(Syntax::Swift));
        assert_eq!(syntax_for(Path::new("ci.yml")), Some(Syntax::Hash));
        assert_eq!(syntax_for(Path::new(".gitignore")), Some(Syntax::Hash));
        assert_eq!(syntax_for(Path::new("Info.plist")), Some(Syntax::Markup));
        assert_eq!(syntax_for(Path::new("README.md")), None);
        assert_eq!(syntax_for(Path::new("Pipeline.canvas")), None);
    }
}
