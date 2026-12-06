use serde::Serialize;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ChangelogSection {
    pub title: String,
    pub items: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ChangelogRelease {
    pub version: String,
    pub date: Option<String>,
    pub sections: Vec<ChangelogSection>,
}

const RELEASE_HEADING: &str = "## ";
const SECTION_HEADING: &str = "### ";
const UNRELEASED: &str = "Unreleased";

fn parse_release_heading(heading: &str) -> (String, Option<String>) {
    let heading = heading.trim();
    let (name, date) = match heading.split_once(" - ") {
        Some((name, date)) => (name, Some(date.trim().to_owned())),
        None => (heading, None),
    };
    let version = name
        .trim()
        .trim_start_matches('[')
        .trim_end_matches(']')
        .trim_start_matches('v')
        .to_owned();
    (version, date.filter(|date| !date.is_empty()))
}

fn bullet_text(line: &str) -> Option<&str> {
    let trimmed = line.trim_start();
    trimmed
        .strip_prefix("- ")
        .or_else(|| trimmed.strip_prefix("* "))
        .map(str::trim)
}

fn is_link_definition(line: &str) -> bool {
    line.starts_with('[') && line.contains("]: ")
}

pub fn parse_release_notes(text: &str) -> Vec<ChangelogSection> {
    let mut sections: Vec<ChangelogSection> = Vec::new();
    for line in text.lines() {
        if let Some(title) = line.strip_prefix(SECTION_HEADING) {
            sections.push(ChangelogSection {
                title: title.trim().to_owned(),
                items: Vec::new(),
            });
        } else if let Some(item) = bullet_text(line) {
            if sections.is_empty() {
                sections.push(ChangelogSection {
                    title: String::new(),
                    items: Vec::new(),
                });
            }
            if let Some(section) = sections.last_mut() {
                section.items.push(item.to_owned());
            }
        } else if line.starts_with(' ')
            && !line.trim().is_empty()
            && let Some(item) = sections
                .last_mut()
                .and_then(|section| section.items.last_mut())
        {
            item.push(' ');
            item.push_str(line.trim());
        }
    }
    sections.retain(|section| !section.items.is_empty());
    sections
}

fn release_bodies(text: &str) -> Vec<(String, String)> {
    let mut releases: Vec<(String, String)> = Vec::new();
    for line in text.lines() {
        if line.starts_with(SECTION_HEADING) {
            if let Some((_, body)) = releases.last_mut() {
                body.push_str(line);
                body.push('\n');
            }
        } else if let Some(heading) = line.strip_prefix(RELEASE_HEADING) {
            releases.push((heading.to_owned(), String::new()));
        } else if !is_link_definition(line)
            && let Some((_, body)) = releases.last_mut()
        {
            body.push_str(line);
            body.push('\n');
        }
    }
    releases
}

pub fn parse_changelog(text: &str) -> Vec<ChangelogRelease> {
    release_bodies(text)
        .into_iter()
        .map(|(heading, body)| {
            let (version, date) = parse_release_heading(&heading);
            ChangelogRelease {
                version,
                date,
                sections: parse_release_notes(&body),
            }
        })
        .filter(|release| !release.sections.is_empty())
        .collect()
}

pub fn released_versions(text: &str) -> Vec<ChangelogRelease> {
    parse_changelog(text)
        .into_iter()
        .filter(|release| !release.version.eq_ignore_ascii_case(UNRELEASED))
        .collect()
}

pub fn release_notes_for(text: &str, version: &str) -> Option<String> {
    let wanted = version.trim().trim_start_matches('v');
    release_bodies(text)
        .into_iter()
        .find(|(heading, _)| parse_release_heading(heading).0 == wanted)
        .map(|(_, body)| format!("{}\n", body.trim()))
        .filter(|body| !body.trim().is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "# Changelog\n\nIntro text.\n\n## [Unreleased]\n\n### Added\n\n- Something upcoming.\n\n## [0.2.0] - 2027-01-15\n\n### Added\n\n- Update checks from GitHub releases.\n- A long entry that\n  wraps onto a second line.\n\n### Fixed\n\n- Board cards no longer overlap.\n\n## [0.1.0] - 2026-12-06\n\n### Added\n\n- First release.\n\n[0.2.0]: https://example.org/compare\n";

    #[test]
    fn releases_sections_and_items_are_parsed() {
        let releases = parse_changelog(SAMPLE);
        let versions: Vec<&str> = releases
            .iter()
            .map(|release| release.version.as_str())
            .collect();
        assert_eq!(versions, vec!["Unreleased", "0.2.0", "0.1.0"]);
        let second = &releases[1];
        assert_eq!(second.date.as_deref(), Some("2027-01-15"));
        assert_eq!(second.sections.len(), 2);
        assert_eq!(second.sections[0].title, "Added");
        assert_eq!(
            second.sections[0].items,
            vec![
                "Update checks from GitHub releases.",
                "A long entry that wraps onto a second line."
            ]
        );
        assert_eq!(
            second.sections[1].items,
            vec!["Board cards no longer overlap."]
        );
        assert_eq!(releases[0].date, None);
    }

    #[test]
    fn unreleased_changes_are_left_out_of_released_versions() {
        let versions: Vec<String> = released_versions(SAMPLE)
            .into_iter()
            .map(|release| release.version)
            .collect();
        assert_eq!(versions, vec!["0.2.0", "0.1.0"]);
    }

    #[test]
    fn notes_for_one_version_are_extracted_as_markdown() {
        let notes = release_notes_for(SAMPLE, "v0.2.0").expect("notes");
        assert!(notes.starts_with("### Added\n"));
        assert!(notes.contains("- Board cards no longer overlap."));
        assert!(!notes.contains("First release"));
        assert!(!notes.contains("example.org"));
        assert_eq!(release_notes_for(SAMPLE, "9.9.9"), None);
        assert_eq!(parse_release_notes(&notes).len(), 2);
    }

    #[test]
    fn notes_without_headings_form_one_untitled_section() {
        let sections = parse_release_notes("- One\n* Two\n\nPlain paragraph.\n");
        assert_eq!(sections.len(), 1);
        assert_eq!(sections[0].title, "");
        assert_eq!(sections[0].items, vec!["One", "Two"]);
    }

    #[test]
    fn translated_changelog_mirrors_the_original() {
        let original = parse_changelog(include_str!("../../../CHANGELOG.md"));
        let translated = parse_changelog(include_str!("../../../CHANGELOG.ru.md"));
        let shape =
            |releases: &[ChangelogRelease]| -> Vec<(String, Option<String>, Vec<(String, usize)>)> {
                releases
                    .iter()
                    .map(|release| {
                        let sections = release
                            .sections
                            .iter()
                            .map(|section| (section.title.clone(), section.items.len()))
                            .collect();
                        (release.version.clone(), release.date.clone(), sections)
                    })
                    .collect()
            };
        assert_eq!(shape(&translated), shape(&original));
    }

    #[test]
    fn repository_changelog_is_well_formed() {
        let text = include_str!("../../../CHANGELOG.md");
        let releases = parse_changelog(text);
        assert!(!releases.is_empty());
        assert!(releases.iter().all(|release| {
            release
                .sections
                .iter()
                .all(|section| !section.title.is_empty())
        }));
    }
}
