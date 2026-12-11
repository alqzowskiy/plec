use plec_core as core;

use crate::error::PlecOutcome;
use crate::types::{ObjectDetail, ObjectType};
use crate::workspace::Workspace;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum Freshness {
    Fresh,
    Stale,
    Unknown,
}

mirror_enum!(Freshness, core::Freshness, [Fresh, Stale, Unknown]);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum StaleReason {
    SourcesChanged,
    NeverVerified,
    UnknownCommit,
    NoSources,
    NoProjectRoot,
    RootUnreachable,
    GitUnavailable,
    NoCommits,
}

mirror_enum!(
    StaleReason,
    core::StaleReason,
    [
        SourcesChanged,
        NeverVerified,
        UnknownCommit,
        NoSources,
        NoProjectRoot,
        RootUnreachable,
        GitUnavailable,
        NoCommits
    ]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ProjectRootState {
    NotSet,
    Missing,
    NotAFolder,
    Ready,
}

mirror_enum!(
    ProjectRootState,
    core::RootState,
    [NotSet, Missing, NotAFolder, Ready]
);

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SourceState {
    pub path: String,
    pub changed: Vec<String>,
    pub missing: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct NoteStaleness {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub state: Freshness,
    pub reason: Option<StaleReason>,
    pub verified: Option<String>,
    pub sources: Vec<SourceState>,
    pub changed: Vec<String>,
}

impl From<core::NoteStaleness> for NoteStaleness {
    fn from(note: core::NoteStaleness) -> Self {
        let changed = note.changed();
        Self {
            id: note.id,
            object_type: note.object_type,
            title: note.title,
            path: note.path,
            state: note.state.into(),
            reason: note.reason.map(Into::into),
            verified: note.verified,
            sources: note
                .sources
                .into_iter()
                .map(|source| SourceState {
                    path: source.path,
                    changed: source.changed,
                    missing: source.missing,
                })
                .collect(),
            changed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ProjectStatus {
    pub root: Option<String>,
    pub path: Option<String>,
    pub root_state: ProjectRootState,
    pub is_git: bool,
    pub git_available: bool,
    pub head: Option<String>,
    pub branch: Option<String>,
    pub notes: u64,
    pub fresh: u64,
    pub stale: u64,
    pub unknown: u64,
}

impl From<core::ProjectStatus> for ProjectStatus {
    fn from(status: core::ProjectStatus) -> Self {
        Self {
            root: status.root,
            path: status.path,
            root_state: status.root_state.into(),
            is_git: status.is_git,
            git_available: status.git_available,
            head: status.head,
            branch: status.branch,
            notes: status.notes,
            fresh: status.fresh,
            stale: status.stale,
            unknown: status.unknown,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ProjectReport {
    pub status: ProjectStatus,
    pub notes: Vec<NoteStaleness>,
}

impl From<core::ProjectReport> for ProjectReport {
    fn from(report: core::ProjectReport) -> Self {
        Self {
            status: report.status.into(),
            notes: report.notes.into_iter().map(Into::into).collect(),
        }
    }
}

#[uniffi::export]
impl Workspace {
    pub fn project_report(&self) -> PlecOutcome<Option<ProjectReport>> {
        Ok(self.core().project_report()?.map(Into::into))
    }

    pub fn project_status(&self) -> PlecOutcome<Option<ProjectStatus>> {
        Ok(self.core().project_status()?.map(Into::into))
    }

    pub fn note_staleness(&self, id: String) -> PlecOutcome<Option<NoteStaleness>> {
        Ok(self.core().note_staleness(&id)?.map(Into::into))
    }

    pub fn stale_notes(&self) -> PlecOutcome<Vec<NoteStaleness>> {
        Ok(self
            .core()
            .stale_notes()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn mark_verified(&self, id: String) -> PlecOutcome<ObjectDetail> {
        Ok(self.core().mark_verified(&id)?.into())
    }
}
