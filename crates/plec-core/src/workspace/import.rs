use crate::arxiv::{ArxivEntry, abstract_url};
use crate::bibtex::{BibEntry, citation_text, parse_bibtex, render_bibtex};
use crate::clock::now_timestamp;
use crate::doi::{DoiEntry, doi_url};
use crate::error::{PlecError, PlecResult};
use crate::export::{ExportedBoard, SpaceExport, render_space_html};
use crate::model::{FieldMap, FieldValue, ObjectDocument, ObjectType};
use crate::seed::Language;

use super::sync::Inner;
use super::views::{BibtexFailure, BibtexImport, ImportOutcome, ObjectDraft, VaultChange};

const DEFAULT_ARXIV_VENUE: &str = "arXiv";

fn paper_draft(title: &str, fields: FieldMap) -> ObjectDraft {
    ObjectDraft {
        object_type: ObjectType::PAPER,
        title: title.to_owned(),
        fields,
        tags: Vec::new(),
        body: String::new(),
        relations: Vec::new(),
    }
}

fn insert_text(fields: &mut FieldMap, name: &str, value: Option<&str>) {
    if let Some(value) = value.map(str::trim).filter(|value| !value.is_empty()) {
        fields.insert(name.to_owned(), FieldValue::Text(value.to_owned()));
    }
}

pub(crate) fn draft_from_arxiv(entry: &ArxivEntry) -> ObjectDraft {
    let mut fields = FieldMap::new();
    fields.insert("authors".into(), FieldValue::List(entry.authors.clone()));
    if let Some(year) = entry.year {
        fields.insert("year".into(), FieldValue::Integer(year));
    }
    let venue = entry.venue.as_deref().unwrap_or(DEFAULT_ARXIV_VENUE);
    insert_text(&mut fields, "venue", Some(venue));
    insert_text(&mut fields, "url", Some(&abstract_url(&entry.arxiv_id)));
    insert_text(&mut fields, "arxiv_id", Some(&entry.arxiv_id));
    insert_text(&mut fields, "abstract", Some(&entry.summary));
    paper_draft(&entry.title, fields)
}

pub(crate) fn draft_from_doi(entry: &DoiEntry) -> ObjectDraft {
    let mut fields = FieldMap::new();
    if !entry.authors.is_empty() {
        fields.insert("authors".into(), FieldValue::List(entry.authors.clone()));
    }
    if let Some(year) = entry.year {
        fields.insert("year".into(), FieldValue::Integer(year));
    }
    insert_text(&mut fields, "venue", entry.venue.as_deref());
    insert_text(&mut fields, "url", Some(&entry.url));
    insert_text(&mut fields, "doi", Some(&entry.doi));
    insert_text(&mut fields, "abstract", entry.summary.as_deref());
    paper_draft(&entry.title, fields)
}

fn draft_from_bibtex(entry: &BibEntry, title: &str) -> ObjectDraft {
    let mut fields = FieldMap::new();
    let authors = entry.authors();
    if !authors.is_empty() {
        fields.insert("authors".into(), FieldValue::List(authors));
    }
    if let Some(year) = entry.year() {
        fields.insert("year".into(), FieldValue::Integer(year));
    }
    let arxiv_id = entry.arxiv_id();
    let doi = entry.field("doi");
    insert_text(
        &mut fields,
        "venue",
        entry.venue().or(arxiv_id.map(|_| DEFAULT_ARXIV_VENUE)),
    );
    let fallback_url = arxiv_id.map(abstract_url).or_else(|| doi.map(doi_url));
    insert_text(
        &mut fields,
        "url",
        entry.field("url").or(fallback_url.as_deref()),
    );
    insert_text(&mut fields, "arxiv_id", arxiv_id);
    insert_text(&mut fields, "doi", doi);
    insert_text(&mut fields, "abstract", entry.field("abstract"));
    paper_draft(title, fields)
}

impl Inner {
    pub fn import_doi_entry(
        &mut self,
        entry: &DoiEntry,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<ImportOutcome> {
        if let Some(existing) = self.index.find_by_doi(&entry.doi)? {
            return Ok(ImportOutcome {
                created: false,
                object: self.detail(&existing)?,
            });
        }
        let id = self.create_object(draft_from_doi(entry), changes)?;
        Ok(ImportOutcome {
            created: true,
            object: self.detail(&id)?,
        })
    }

    fn existing_paper_for(&self, entry: &BibEntry, title: &str) -> PlecResult<Option<String>> {
        if let Some(doi) = entry.field("doi")
            && let Some(found) = self.index.find_by_doi(doi)?
        {
            return Ok(Some(found));
        }
        if let Some(arxiv_id) = entry.arxiv_id()
            && let Some(found) = self.index.find_by_arxiv_id(arxiv_id)?
        {
            return Ok(Some(found));
        }
        self.index.find_paper_by_title(title)
    }

    pub fn import_bibtex(
        &mut self,
        text: &str,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<BibtexImport> {
        let entries = parse_bibtex(text);
        if entries.is_empty() {
            return Err(PlecError::invalid(
                "no BibTeX entries were found in this text",
            ));
        }
        let mut import = BibtexImport::default();
        for entry in &entries {
            let Some(title) = entry.title() else {
                import.failed.push(BibtexFailure {
                    key: entry.key.clone(),
                    message: "the entry has no title".to_owned(),
                });
                continue;
            };
            let outcome = match self.existing_paper_for(entry, title) {
                Ok(Some(existing)) => self.index.summary(&existing).map(|found| (false, found)),
                Ok(None) => self
                    .create_object(draft_from_bibtex(entry, title), changes)
                    .and_then(|id| self.index.summary(&id))
                    .map(|created| (true, created)),
                Err(error) => Err(error),
            };
            match outcome {
                Ok((true, Some(summary))) => import.created.push(summary),
                Ok((false, Some(summary))) => import.existing.push(summary),
                Ok((_, None)) => import.failed.push(BibtexFailure {
                    key: entry.key.clone(),
                    message: "the paper could not be read back".to_owned(),
                }),
                Err(error) => import.failed.push(BibtexFailure {
                    key: entry.key.clone(),
                    message: error.to_string(),
                }),
            }
        }
        Ok(import)
    }

    fn paper_document(&self, id: &str) -> PlecResult<ObjectDocument> {
        let loaded = self.load_object(id.trim())?;
        if loaded.document.object_type != ObjectType::PAPER {
            return Err(PlecError::invalid(format!(
                "'{}' is not a paper",
                loaded.document.title
            )));
        }
        Ok(loaded.document)
    }

    pub fn export_bibtex(&self, ids: Option<&[String]>) -> PlecResult<String> {
        let ids = match ids {
            Some(ids) => ids.to_vec(),
            None => self.index.ids_by_title(&ObjectType::PAPER)?,
        };
        let documents = ids
            .iter()
            .map(|id| self.paper_document(id))
            .collect::<PlecResult<Vec<_>>>()?;
        Ok(render_bibtex(&documents))
    }

    pub fn export_html(&self, title: &str, language: Language) -> PlecResult<String> {
        let mut documents: Vec<ObjectDocument> = Vec::new();
        let mut order: Vec<ObjectType> = vec![
            ObjectType::DIRECTION,
            ObjectType::PAPER,
            ObjectType::CONCEPT,
            ObjectType::IDEA,
        ];
        for definition in &self.description().types {
            if !order.contains(&definition.id) {
                order.push(definition.id.clone());
            }
        }
        for object_type in &order {
            for id in self.index.ids_by_title(object_type)? {
                documents.push(self.load_object(&id)?.document);
            }
        }
        let mut boards: Vec<ExportedBoard> = Vec::new();
        for board in self.index.boards()? {
            if let Ok((canvas, _)) = self.load_board(&board.path) {
                boards.push(ExportedBoard {
                    name: board.name,
                    canvas,
                });
            }
        }
        let generated = now_timestamp();
        Ok(render_space_html(&SpaceExport {
            title,
            generated: generated.split('T').next().unwrap_or(&generated),
            language,
            documents: &documents,
            boards: &boards,
            space: self.description(),
        }))
    }

    pub fn citation(&self, id: &str) -> PlecResult<String> {
        Ok(citation_text(&self.paper_document(id)?))
    }
}
