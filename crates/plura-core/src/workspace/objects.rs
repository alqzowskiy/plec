use std::fs;

use serde_yaml::Mapping;

use crate::arxiv::{ArxivEntry, abstract_url};
use crate::clock::now_timestamp;
use crate::error::{PluraError, PluraResult};
use crate::frontmatter::new_object_id;
use crate::index::{qualified_name, qualified_name_key};
use crate::links::{normalize_key, rewrite_wikilinks};
use crate::model::{FieldMap, FieldValue, ObjectDocument, ObjectType, Relation, RelationType};
use crate::schema::{apply_default_choices, clean_list, field_spec, normalize_field};
use crate::seed::SeedObject;
use crate::vault::{
    OBJECT_EXTENSION, file_stem_for_title, folder_of, stem_of, unique_relative_path,
};

use super::sync::Inner;
use super::views::{ObjectDetail, ObjectDraft, ObjectPatch, RelationView, VaultChange};

const DEFAULT_VENUE: &str = "arXiv";

pub(crate) fn clean_title(title: &str) -> PluraResult<String> {
    let cleaned = title.split_whitespace().collect::<Vec<_>>().join(" ");
    if cleaned.is_empty() {
        Err(PluraError::invalid("title must not be empty"))
    } else {
        Ok(cleaned)
    }
}

fn clean_tags(tags: Vec<String>) -> Vec<String> {
    clean_list(
        tags.into_iter()
            .map(|tag| tag.trim().trim_start_matches('#').to_owned())
            .collect(),
    )
}

fn same_path(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

fn replacement_for(replacements: &[(String, String)], key: &str) -> Option<String> {
    replacements
        .iter()
        .find(|(stale, _)| stale == key)
        .map(|(_, target)| target.clone())
}

pub(crate) fn draft_from_seed(seed: SeedObject) -> ObjectDraft {
    ObjectDraft {
        object_type: seed.object_type,
        title: seed.title,
        fields: seed.fields,
        tags: Vec::new(),
        body: seed.body,
        relations: Vec::new(),
    }
}

pub(crate) fn draft_from_arxiv(entry: &ArxivEntry) -> ObjectDraft {
    let mut fields = FieldMap::new();
    fields.insert("authors".into(), FieldValue::List(entry.authors.clone()));
    if let Some(year) = entry.year {
        fields.insert("year".into(), FieldValue::Integer(year));
    }
    let venue = entry
        .venue
        .clone()
        .unwrap_or_else(|| DEFAULT_VENUE.to_owned());
    fields.insert("venue".into(), FieldValue::Text(venue));
    fields.insert(
        "url".into(),
        FieldValue::Text(abstract_url(&entry.arxiv_id)),
    );
    fields.insert("arxiv_id".into(), FieldValue::Text(entry.arxiv_id.clone()));
    fields.insert("abstract".into(), FieldValue::Text(entry.summary.clone()));
    ObjectDraft {
        object_type: ObjectType::Paper,
        title: entry.title.clone(),
        fields,
        tags: Vec::new(),
        body: String::new(),
        relations: Vec::new(),
    }
}

impl Inner {
    fn require_object(&self, id: &str) -> PluraResult<()> {
        self.index
            .locate(id)?
            .map(|_| ())
            .ok_or_else(|| PluraError::not_found(format!("object '{id}'")))
    }

    pub fn detail(&self, id: &str) -> PluraResult<ObjectDetail> {
        let loaded = self.load_object(id)?;
        let document = loaded.document;
        let relations = document
            .relations
            .iter()
            .map(|relation| {
                Ok(RelationView {
                    relation_type: relation.relation_type,
                    target: self.index.object_ref(&relation.target_id)?,
                    target_id: relation.target_id.clone(),
                })
            })
            .collect::<PluraResult<Vec<_>>>()?;
        Ok(ObjectDetail {
            links: self.index.outgoing_links(id)?,
            backlinks: self.index.backlinks(id)?,
            boards: self.index.boards_containing(id, &loaded.path)?,
            id: document.id,
            object_type: document.object_type,
            title: document.title,
            path: loaded.path,
            revision: loaded.revision,
            created: document.created,
            updated: document.updated,
            tags: document.tags,
            fields: document.fields,
            body: document.body,
            relations,
        })
    }

    pub fn create_object(
        &mut self,
        draft: ObjectDraft,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let title = clean_title(&draft.title)?;
        let mut fields = FieldMap::new();
        for (name, value) in draft.fields {
            if let Some(value) = normalize_field(draft.object_type, &name, value)? {
                fields.insert(name, value);
            }
        }
        apply_default_choices(draft.object_type, &mut fields);
        let mut relations: Vec<Relation> = Vec::new();
        for relation in draft.relations {
            self.require_object(&relation.target_id)?;
            self.ensure_persisted(&relation.target_id, changes)?;
            if !relations.contains(&relation) {
                relations.push(relation);
            }
        }
        let now = now_timestamp();
        let document = ObjectDocument {
            id: new_object_id(),
            object_type: draft.object_type,
            title,
            tags: clean_tags(draft.tags),
            created: now.clone(),
            updated: now,
            relations,
            fields,
            extra: Mapping::new(),
            body: draft.body,
        };
        let path = unique_relative_path(
            draft.object_type.folder(),
            &file_stem_for_title(&document.title),
            OBJECT_EXTENSION,
            |candidate| self.is_taken(candidate),
        );
        self.store_object(&path, &document, changes)?;
        Ok(document.id)
    }

    pub fn update_object(
        &mut self,
        id: &str,
        patch: ObjectPatch,
        expected_revision: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<()> {
        let loaded = self.load_object(id)?;
        if loaded.revision != expected_revision.trim() {
            return Err(PluraError::RevisionConflict {
                current_revision: loaded.revision,
            });
        }
        let mut document = loaded.document;
        let previous_title = document.title.clone();
        if let Some(title) = patch.title {
            document.title = clean_title(&title)?;
        }
        for (name, value) in patch.fields {
            let normalized = match value {
                Some(value) => normalize_field(document.object_type, &name, value)?,
                None => {
                    field_spec(document.object_type, &name).ok_or_else(|| {
                        PluraError::invalid(format!(
                            "unknown field '{name}' for {}",
                            document.object_type.as_str()
                        ))
                    })?;
                    None
                }
            };
            match normalized {
                Some(value) => document.fields.insert(name, value),
                None => document.fields.remove(&name),
            };
        }
        apply_default_choices(document.object_type, &mut document.fields);
        if let Some(tags) = patch.tags {
            document.tags = clean_tags(tags);
        }
        if let Some(body) = patch.body {
            document.body = body;
        }
        document.updated = now_timestamp();
        let path = if document.title == previous_title {
            loaded.path
        } else {
            self.rename_object(&loaded.path, &previous_title, &mut document, changes)?
        };
        self.store_object(&path, &document, changes)?;
        Ok(())
    }

    fn rename_object(
        &mut self,
        previous_path: &str,
        previous_title: &str,
        document: &mut ObjectDocument,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<String> {
        let previous_stem = stem_of(previous_path).to_owned();
        let mut stale_names: Vec<String> = Vec::new();
        for key in [normalize_key(&previous_stem), normalize_key(previous_title)] {
            let resolves_here = self
                .index
                .resolve_name(&key)?
                .is_some_and(|resolved| resolved.id == document.id);
            if resolves_here && !stale_names.contains(&key) {
                stale_names.push(key);
            }
        }
        let wanted_stem = file_stem_for_title(&document.title);
        let path = if wanted_stem == previous_stem {
            previous_path.to_owned()
        } else {
            let candidate = unique_relative_path(
                folder_of(previous_path),
                &wanted_stem,
                OBJECT_EXTENSION,
                |candidate| !same_path(candidate, previous_path) && self.is_taken(candidate),
            );
            fs::rename(
                self.paths.absolute(previous_path),
                self.paths.absolute(&candidate),
            )?;
            self.known.remove(previous_path);
            candidate
        };
        let stem = stem_of(&path).to_owned();
        let mut kept_keys = vec![normalize_key(&stem), normalize_key(&document.title)];
        kept_keys.extend(
            document
                .list_field("aliases")
                .iter()
                .map(|alias| normalize_key(alias)),
        );
        stale_names.retain(|key| !kept_keys.contains(key));
        let stem_belongs_to_another_object = self
            .index
            .resolve_name(&stem)?
            .is_some_and(|resolved| resolved.id != document.id);
        let qualified_target = qualified_name(&path).to_owned();
        let short_target = if stem_belongs_to_another_object {
            qualified_target.clone()
        } else {
            stem
        };
        let mut replacements: Vec<(String, String)> = stale_names
            .iter()
            .map(|key| (key.clone(), short_target.clone()))
            .collect();
        if path != previous_path {
            replacements.push((qualified_name_key(previous_path), qualified_target));
        }
        if let Some(rewritten) =
            rewrite_wikilinks(&document.body, |key| replacement_for(&replacements, key))
        {
            document.body = rewritten;
        }
        let stale_keys: Vec<String> = replacements.iter().map(|(key, _)| key.clone()).collect();
        for source in self.index.sources_linking_to(&stale_keys)? {
            if source.id != document.id {
                self.rewrite_links_in(&source.id, &replacements, changes);
            }
        }
        if document.object_type == ObjectType::Direction {
            for source in self.index.sources_in_directions(&stale_names)? {
                if source.id != document.id {
                    self.rename_direction_in(&source.id, &stale_names, &document.title, changes);
                }
            }
        }
        self.repoint_boards(&document.id, previous_path, &path, changes)?;
        Ok(path)
    }

    fn rewrite_links_in(
        &mut self,
        source_id: &str,
        replacements: &[(String, String)],
        changes: &mut Vec<VaultChange>,
    ) {
        let Ok(loaded) = self.load_object(source_id) else {
            return;
        };
        let rewritten = rewrite_wikilinks(&loaded.document.body, |key| {
            replacement_for(replacements, key)
        });
        if let Some(rewritten) = rewritten {
            let mut document = loaded.document;
            document.body = rewritten;
            let _ = self.store_object(&loaded.path, &document, changes);
        }
    }

    fn rename_direction_in(
        &mut self,
        source_id: &str,
        stale_keys: &[String],
        title: &str,
        changes: &mut Vec<VaultChange>,
    ) {
        let Ok(loaded) = self.load_object(source_id) else {
            return;
        };
        let mut document = loaded.document;
        let renamed: Vec<String> = document
            .list_field("directions")
            .iter()
            .map(|direction| {
                if stale_keys.contains(&normalize_key(direction)) {
                    title.to_owned()
                } else {
                    direction.clone()
                }
            })
            .collect();
        if renamed != document.list_field("directions") {
            document.fields.insert(
                "directions".to_owned(),
                FieldValue::List(clean_list(renamed)),
            );
            let _ = self.store_object(&loaded.path, &document, changes);
        }
    }

    pub fn link_objects(
        &mut self,
        source_id: &str,
        target_id: &str,
        relation_type: RelationType,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<()> {
        if source_id == target_id {
            return Err(PluraError::invalid("an object cannot be linked to itself"));
        }
        self.require_object(target_id)?;
        let loaded = self.load_object(source_id)?;
        self.ensure_persisted(target_id, changes)?;
        let mut document = loaded.document;
        let relation = Relation {
            relation_type,
            target_id: target_id.to_owned(),
        };
        if !document.relations.contains(&relation) {
            document.relations.push(relation);
            document.updated = now_timestamp();
            self.store_object(&loaded.path, &document, changes)?;
        }
        Ok(())
    }

    pub fn unlink_objects(
        &mut self,
        source_id: &str,
        target_id: &str,
        relation_type: Option<RelationType>,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<()> {
        let loaded = self.load_object(source_id)?;
        let mut document = loaded.document;
        let before = document.relations.len();
        document.relations.retain(|relation| {
            relation.target_id != target_id
                || relation_type.is_some_and(|wanted| wanted != relation.relation_type)
        });
        if document.relations.len() == before {
            return Err(PluraError::not_found(format!(
                "relation from '{source_id}' to '{target_id}'"
            )));
        }
        document.updated = now_timestamp();
        self.store_object(&loaded.path, &document, changes)?;
        Ok(())
    }

    pub fn attach_pdf(
        &mut self,
        id: &str,
        relative: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PluraResult<()> {
        let loaded = self.load_object(id)?;
        if loaded.document.text_field("pdf") == Some(relative) {
            return Ok(());
        }
        let mut document = loaded.document;
        document
            .fields
            .insert("pdf".to_owned(), FieldValue::Text(relative.to_owned()));
        document.updated = now_timestamp();
        self.store_object(&loaded.path, &document, changes)?;
        Ok(())
    }
}
