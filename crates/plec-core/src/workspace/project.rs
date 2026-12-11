use std::collections::BTreeMap;

use crate::error::{PlecError, PlecResult};
use crate::index::ListQuery;
use crate::model::FieldValue;
use crate::project::{
    Git, HeadLookup, NoteSources, NoteStaleness, ProjectReport, ProjectStatus, RootState,
    VERIFIED_FIELD, assess, head_commit, root_state_of, tracked_types, tracks_staleness,
};

use super::Workspace;
use super::views::{ObjectDetail, ObjectPatch};

pub const NOT_A_PROJECT: &str = "this space keeps no project memory: its space.yaml has no \
project section. Create a space from the Project preset, or add a project section with a root \
to space.yaml";

struct Gathered {
    root: Option<String>,
    notes: Vec<NoteSources>,
}

impl Workspace {
    fn gather_project_notes(&self, only: Option<&str>) -> PlecResult<Option<Gathered>> {
        self.read(|inner| {
            let description = inner.description();
            let Some(project) = &description.project else {
                return Ok(None);
            };
            let types = tracked_types(description);
            let summaries = match only {
                Some(id) => {
                    let summary = inner
                        .index
                        .summary(id)?
                        .ok_or_else(|| PlecError::not_found(format!("object '{id}'")))?;
                    vec![summary]
                }
                None => {
                    let mut found = Vec::new();
                    for object_type in &types {
                        let page = inner.index.list(&ListQuery {
                            object_type: Some(object_type.clone()),
                            limit: 0,
                            ..ListQuery::default()
                        })?;
                        found.extend(page.items);
                    }
                    found
                }
            };
            let notes = summaries
                .into_iter()
                .map(|summary| inner.typed(summary))
                .filter(|summary| types.contains(&summary.object_type))
                .map(|summary| {
                    NoteSources::from_fields(
                        &summary.id,
                        &summary.object_type,
                        &summary.title,
                        &summary.path,
                        &summary.fields,
                        &summary.updated,
                    )
                })
                .collect();
            Ok(Some(Gathered {
                root: project.root.clone(),
                notes,
            }))
        })
    }

    fn assess_project(&self, gathered: &Gathered) -> ProjectReport {
        let git = Git::find();
        let mut cache = super::lock(&self.project);
        assess(
            &mut cache,
            git.as_ref(),
            self.root(),
            gathered.root.as_deref(),
            &gathered.notes,
        )
    }

    pub fn project_report(&self) -> PlecResult<Option<ProjectReport>> {
        Ok(self
            .gather_project_notes(None)?
            .map(|gathered| self.assess_project(&gathered)))
    }

    pub fn project_status(&self) -> PlecResult<Option<ProjectStatus>> {
        Ok(self.project_report()?.map(|report| report.status))
    }

    pub fn stale_notes(&self) -> PlecResult<Vec<NoteStaleness>> {
        Ok(self
            .project_report()?
            .map(|report| report.stale_notes())
            .unwrap_or_default())
    }

    pub fn note_staleness(&self, id: &str) -> PlecResult<Option<NoteStaleness>> {
        let Some(gathered) = self.gather_project_notes(Some(id.trim()))? else {
            return Ok(None);
        };
        if gathered.notes.is_empty() {
            return Ok(None);
        }
        Ok(self.assess_project(&gathered).notes.into_iter().next())
    }

    pub fn mark_verified(&self, id: &str) -> PlecResult<ObjectDetail> {
        let id = id.trim();
        let detail = self.get_object(id)?;
        let description = self.space_description();
        let project = description
            .project
            .as_ref()
            .ok_or_else(|| PlecError::invalid(NOT_A_PROJECT))?;
        let tracked = description
            .type_definition(&detail.object_type)
            .is_some_and(tracks_staleness);
        if !tracked {
            return Err(PlecError::invalid(format!(
                "'{}' has no sources and verified fields; only project notes such as modules, \
                 decisions and terms can be marked as checked",
                detail.title
            )));
        }
        let path = match root_state_of(self.root(), project.root.as_deref()) {
            (RootState::Ready, Some(path)) => path,
            (RootState::NotSet, _) => {
                return Err(PlecError::invalid(
                    "this project has no code folder yet; choose it in Settings or set \
                     project.root in space.yaml",
                ));
            }
            (_, path) => {
                return Err(PlecError::invalid(format!(
                    "the code folder {} cannot be found",
                    path.map(|path| path.display().to_string())
                        .unwrap_or_default()
                )));
            }
        };
        let head = {
            let git = Git::find();
            let mut cache = super::lock(&self.project);
            head_commit(&mut cache, git.as_ref(), &path)
        };
        let commit = match head {
            HeadLookup::Commit(commit) => commit,
            HeadLookup::NoCommits => {
                return Err(PlecError::invalid(
                    "the git repository of this project has no commits yet, so there is no \
                     commit to mark the note with",
                ));
            }
            HeadLookup::NotRepository => {
                return Err(PlecError::invalid(
                    "the code folder is not a git repository, so there is no commit to mark the \
                     note with. Without git, a note counts as checked once it is saved after its \
                     sources changed",
                ));
            }
            HeadLookup::GitUnavailable => {
                return Err(PlecError::invalid(
                    "git is not installed or did not answer, so the current commit is unknown",
                ));
            }
        };
        let patch = || {
            let mut fields = BTreeMap::new();
            fields.insert(
                VERIFIED_FIELD.to_owned(),
                Some(FieldValue::Text(commit.clone())),
            );
            ObjectPatch {
                fields,
                ..ObjectPatch::default()
            }
        };
        match self.update_object(id, patch(), &detail.revision) {
            Err(PlecError::RevisionConflict { current_revision }) => {
                self.update_object(id, patch(), &current_revision)
            }
            outcome => outcome,
        }
    }

    pub fn link_target(&self, id: &str) -> PlecResult<Option<String>> {
        self.read(|inner| inner.index.link_target(id.trim()))
    }

    pub fn search_any(
        &self,
        text: &str,
        object_types: &[crate::model::ObjectType],
        limit: u32,
    ) -> PlecResult<Vec<crate::index::SearchHit>> {
        self.read(|inner| inner.index.search_any(text, object_types, limit))
    }
}
