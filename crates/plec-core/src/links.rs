use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WikiLink {
    pub target: String,
    pub heading: Option<String>,
    pub display: Option<String>,
    pub embedded: bool,
    pub range: Range<usize>,
}

pub(crate) fn parser_options() -> Options {
    Options::ENABLE_WIKILINKS
        | Options::ENABLE_MATH
        | Options::ENABLE_TABLES
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_TASKLISTS
}

pub fn normalize_key(name: &str) -> String {
    name.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

pub fn extract_wikilinks(markdown: &str) -> Vec<WikiLink> {
    Parser::new_ext(markdown, parser_options())
        .into_offset_iter()
        .filter_map(|(event, range)| match event {
            Event::Start(Tag::Link {
                link_type: LinkType::WikiLink { .. },
                ..
            })
            | Event::Start(Tag::Image {
                link_type: LinkType::WikiLink { .. },
                ..
            }) => parse_wikilink_source(markdown, range),
            _ => None,
        })
        .collect()
}

fn parse_wikilink_source(markdown: &str, range: Range<usize>) -> Option<WikiLink> {
    let source = markdown.get(range.clone())?;
    let (embedded, source) = match source.strip_prefix('!') {
        Some(rest) => (true, rest),
        None => (false, source),
    };
    let inner = source.strip_prefix("[[")?.strip_suffix("]]")?;
    let (target_part, display) = match inner.split_once('|') {
        Some((target_part, display)) => (target_part, Some(display.trim().to_owned())),
        None => (inner, None),
    };
    let (target, heading) = match target_part.split_once('#') {
        Some((target, heading)) => (target, Some(heading.trim().to_owned())),
        None => (target_part, None),
    };
    let target = target.trim();
    if target.is_empty() {
        return None;
    }
    Some(WikiLink {
        target: target.to_owned(),
        heading: heading.filter(|heading| !heading.is_empty()),
        display: display.filter(|display| !display.is_empty()),
        embedded,
        range,
    })
}

pub fn rewrite_wikilinks(
    markdown: &str,
    replacement_for: impl Fn(&str) -> Option<String>,
) -> Option<String> {
    let replacements: Vec<(WikiLink, String)> = extract_wikilinks(markdown)
        .into_iter()
        .filter_map(|link| {
            let target = replacement_for(&normalize_key(&link.target))?;
            Some((link, target))
        })
        .collect();
    if replacements.is_empty() {
        return None;
    }
    let mut rewritten = String::with_capacity(markdown.len());
    let mut cursor = 0usize;
    for (link, target) in replacements {
        rewritten.push_str(&markdown[cursor..link.range.start]);
        rewritten.push_str(&render_wikilink(&link, &target));
        cursor = link.range.end;
    }
    rewritten.push_str(&markdown[cursor..]);
    Some(rewritten)
}

fn render_wikilink(link: &WikiLink, target: &str) -> String {
    let mut rendered = String::new();
    if link.embedded {
        rendered.push('!');
    }
    rendered.push_str("[[");
    rendered.push_str(target);
    if let Some(heading) = &link.heading {
        rendered.push('#');
        rendered.push_str(heading);
    }
    if let Some(display) = &link.display {
        rendered.push('|');
        rendered.push_str(display);
    }
    rendered.push_str("]]");
    rendered
}

pub fn plain_text_preview(markdown: &str, max_characters: usize) -> String {
    let mut collected = String::new();
    for event in Parser::new_ext(markdown, parser_options()) {
        match event {
            Event::Text(text)
            | Event::Code(text)
            | Event::InlineMath(text)
            | Event::DisplayMath(text) => collected.push_str(&text),
            Event::SoftBreak | Event::HardBreak | Event::Rule => collected.push(' '),
            Event::End(
                TagEnd::Paragraph
                | TagEnd::Heading(_)
                | TagEnd::Item
                | TagEnd::CodeBlock
                | TagEnd::TableCell,
            ) => collected.push(' '),
            _ => {}
        }
        if collected.chars().count() > max_characters * 2 {
            break;
        }
    }
    truncate_characters(
        &collected.split_whitespace().collect::<Vec<_>>().join(" "),
        max_characters,
    )
}

pub fn truncate_characters(text: &str, max_characters: usize) -> String {
    if text.chars().count() <= max_characters {
        return text.to_owned();
    }
    let mut truncated: String = text.chars().take(max_characters).collect();
    truncated.truncate(truncated.trim_end().len());
    truncated.push('…');
    truncated
}

#[cfg(test)]
mod tests {
    use super::*;

    fn targets(markdown: &str) -> Vec<String> {
        extract_wikilinks(markdown)
            .into_iter()
            .map(|link| link.target)
            .collect()
    }

    #[test]
    fn plain_and_piped_links_are_found() {
        let links = extract_wikilinks("See [[Mode Collapse]] and [[Entropy|H]].");
        assert_eq!(links.len(), 2);
        assert_eq!(links[0].target, "Mode Collapse");
        assert_eq!(links[0].display, None);
        assert_eq!(links[1].target, "Entropy");
        assert_eq!(links[1].display.as_deref(), Some("H"));
    }

    #[test]
    fn heading_is_split_from_target() {
        let links = extract_wikilinks("[[Entropy#Definition|def]]");
        assert_eq!(links[0].target, "Entropy");
        assert_eq!(links[0].heading.as_deref(), Some("Definition"));
        assert_eq!(links[0].display.as_deref(), Some("def"));
    }

    #[test]
    fn links_in_code_are_ignored() {
        let markdown = "`[[Inline]]`\n\n```\n[[Block]]\n```\n\n[[Real]]\n";
        assert_eq!(targets(markdown), vec!["Real".to_owned()]);
    }

    #[test]
    fn unicode_targets_are_supported() {
        assert_eq!(
            targets("Смотри [[Главная гипотеза]] здесь"),
            vec!["Главная гипотеза".to_owned()]
        );
    }

    #[test]
    fn embeds_count_as_links() {
        let links = extract_wikilinks("![[Diagram]]");
        assert_eq!(links.len(), 1);
        assert!(links[0].embedded);
        assert_eq!(links[0].target, "Diagram");
    }

    #[test]
    fn several_links_in_lists_and_headings_are_found() {
        let markdown = "# About [[A]]\n\n- item [[B]]\n- [[C|see]]\n\n> quote [[D]]\n";
        assert_eq!(targets(markdown), vec!["A", "B", "C", "D"]);
    }

    #[test]
    fn keys_ignore_case_and_extra_whitespace() {
        assert_eq!(normalize_key("  Mode   Collapse "), "mode collapse");
        assert_eq!(normalize_key("ЭНТРОПИЯ"), "энтропия");
    }

    #[test]
    fn rewrite_keeps_heading_and_display() {
        let markdown = "A [[Old Name#Part|shown]] and [[old name]] but [[Other]].";
        let rewritten = rewrite_wikilinks(markdown, |key| {
            (key == "old name").then(|| "New Name".to_owned())
        });
        assert_eq!(
            rewritten.as_deref(),
            Some("A [[New Name#Part|shown]] and [[New Name]] but [[Other]].")
        );
    }

    #[test]
    fn rewrite_returns_none_when_nothing_matches() {
        assert_eq!(
            rewrite_wikilinks("[[A]]", |key| (key == "b").then(|| "C".to_owned())),
            None
        );
    }

    #[test]
    fn preview_strips_markup_and_truncates() {
        let markdown = "# Title\n\nSome **bold** text with [[Link|shown]] and `code`.\n\n- item";
        assert_eq!(
            plain_text_preview(markdown, 200),
            "Title Some bold text with shown and code. item"
        );
        assert_eq!(plain_text_preview(markdown, 10), "Title Some…");
    }
}
