use std::path::Path;

use plura_core as core;
use plura_core::changelog;
use plura_core::update::{self, HttpReleaseSource};

use crate::error::PluraOutcome;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChangelogSection {
    pub title: String,
    pub items: Vec<String>,
}

impl From<changelog::ChangelogSection> for ChangelogSection {
    fn from(section: changelog::ChangelogSection) -> Self {
        Self {
            title: section.title,
            items: section.items,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChangelogRelease {
    pub version: String,
    pub date: Option<String>,
    pub sections: Vec<ChangelogSection>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReleaseInfo {
    pub version: String,
    pub notes: String,
    pub sections: Vec<ChangelogSection>,
    pub page_url: String,
    pub published: String,
    pub package_url: Option<String>,
    pub package_checksum: Option<String>,
}

impl From<update::ReleaseInfo> for ReleaseInfo {
    fn from(release: update::ReleaseInfo) -> Self {
        Self {
            sections: changelog::parse_release_notes(&release.notes)
                .into_iter()
                .map(Into::into)
                .collect(),
            version: release.version,
            notes: release.notes,
            page_url: release.page_url,
            published: release.published,
            package_url: release.package_url,
            package_checksum: release.package_checksum,
        }
    }
}

impl From<ReleaseInfo> for update::ReleaseInfo {
    fn from(release: ReleaseInfo) -> Self {
        Self {
            version: release.version,
            notes: release.notes,
            page_url: release.page_url,
            published: release.published,
            package_url: release.package_url,
            package_checksum: release.package_checksum,
        }
    }
}

#[uniffi::export]
pub fn released_changelog(text: String) -> Vec<ChangelogRelease> {
    changelog::released_versions(&text)
        .into_iter()
        .map(|release| ChangelogRelease {
            version: release.version,
            date: release.date,
            sections: release.sections.into_iter().map(Into::into).collect(),
        })
        .collect()
}

#[uniffi::export]
pub fn check_for_update() -> PluraOutcome<Option<ReleaseInfo>> {
    let source = HttpReleaseSource::new()?;
    Ok(update::available_update(&source, core::version())?.map(Into::into))
}

#[uniffi::export]
pub fn download_update(release: ReleaseInfo, folder: String) -> PluraOutcome<String> {
    let source = HttpReleaseSource::new()?;
    let package = update::download_package(&source, &release.into(), Path::new(&folder))?;
    Ok(package.display().to_string())
}

#[uniffi::export]
pub fn is_newer_version(candidate: String, current: String) -> bool {
    update::is_newer(&candidate, &current)
}
