use std::path::Path;
use std::time::Duration;

use rusqlite::types::Value as SqlValue;
use rusqlite::{Connection, OptionalExtension, Row, params, params_from_iter};
use serde::{Deserialize, Serialize};

use crate::error::PlecResult;
use crate::links::{extract_wikilinks, normalize_key, plain_text_preview, truncate_characters};
use crate::model::{
    BuiltinKind, FieldMap, FieldValue, ObjectDocument, ObjectRef, ObjectType, is_identifier,
};
use crate::schema::{FieldDefinition, FieldKind};
use crate::vault::{FileStamp, stem_of};

const SCHEMA_VERSION: &str = "1";
const PREVIEW_CHARACTERS: usize = 240;
const NAME_RANK_STEM: i64 = 0;
const NAME_RANK_TITLE: i64 = 1;
const NAME_RANK_ALIAS: i64 = 2;

const SCHEMA: &str = "
CREATE TABLE objects (
    row_id INTEGER PRIMARY KEY,
    id TEXT NOT NULL UNIQUE,
    object_type TEXT NOT NULL,
    path TEXT NOT NULL,
    path_key TEXT NOT NULL UNIQUE,
    stem_key TEXT NOT NULL,
    title TEXT NOT NULL,
    title_key TEXT NOT NULL,
    revision TEXT NOT NULL,
    created TEXT NOT NULL,
    updated TEXT NOT NULL,
    status TEXT,
    stance TEXT,
    year INTEGER,
    arxiv_id TEXT,
    directions_text TEXT NOT NULL,
    fields_json TEXT NOT NULL,
    tags_json TEXT NOT NULL,
    preview TEXT NOT NULL,
    file_size INTEGER NOT NULL,
    file_modified INTEGER NOT NULL
);
CREATE INDEX objects_by_type ON objects(object_type);
CREATE INDEX objects_by_arxiv ON objects(arxiv_id);
CREATE INDEX objects_by_stem ON objects(stem_key);
CREATE TABLE names (
    object_row INTEGER NOT NULL REFERENCES objects(row_id) ON DELETE CASCADE,
    name_key TEXT NOT NULL,
    rank INTEGER NOT NULL
);
CREATE INDEX names_by_key ON names(name_key);
CREATE INDEX names_by_object ON names(object_row);
CREATE TABLE tags (
    object_row INTEGER NOT NULL REFERENCES objects(row_id) ON DELETE CASCADE,
    tag TEXT NOT NULL,
    tag_key TEXT NOT NULL
);
CREATE INDEX tags_by_key ON tags(tag_key);
CREATE INDEX tags_by_object ON tags(object_row);
CREATE TABLE directions (
    object_row INTEGER NOT NULL REFERENCES objects(row_id) ON DELETE CASCADE,
    direction_key TEXT NOT NULL
);
CREATE INDEX directions_by_key ON directions(direction_key);
CREATE INDEX directions_by_object ON directions(object_row);
CREATE TABLE links (
    object_row INTEGER NOT NULL REFERENCES objects(row_id) ON DELETE CASCADE,
    target_key TEXT NOT NULL,
    target_text TEXT NOT NULL
);
CREATE INDEX links_by_target ON links(target_key);
CREATE INDEX links_by_object ON links(object_row);
CREATE TABLE relations (
    object_row INTEGER NOT NULL REFERENCES objects(row_id) ON DELETE CASCADE,
    relation_type TEXT NOT NULL,
    target_id TEXT NOT NULL
);
CREATE INDEX relations_by_target ON relations(target_id);
CREATE INDEX relations_by_object ON relations(object_row);
CREATE VIRTUAL TABLE search USING fts5(
    title, details, body,
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE TABLE boards (
    path TEXT PRIMARY KEY,
    path_key TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    revision TEXT NOT NULL,
    item_count INTEGER NOT NULL,
    file_size INTEGER NOT NULL,
    file_modified INTEGER NOT NULL
);
CREATE TABLE board_items (
    board_path TEXT NOT NULL REFERENCES boards(path) ON DELETE CASCADE,
    object_id TEXT,
    file_path TEXT
);
CREATE INDEX board_items_by_board ON board_items(board_path);
CREATE INDEX board_items_by_object ON board_items(object_id);
CREATE INDEX board_items_by_file ON board_items(file_path);
";

const DROP_SCHEMA: &str = "
DROP TABLE IF EXISTS board_items;
DROP TABLE IF EXISTS boards;
DROP TABLE IF EXISTS search;
DROP TABLE IF EXISTS relations;
DROP TABLE IF EXISTS links;
DROP TABLE IF EXISTS directions;
DROP TABLE IF EXISTS tags;
DROP TABLE IF EXISTS names;
DROP TABLE IF EXISTS objects;
";

const SUMMARY_COLUMNS: &str = "o.id, o.object_type, o.title, o.path, o.revision, o.created, \
     o.updated, o.fields_json, o.tags_json, o.preview";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SortKey {
    #[default]
    Title,
    Year,
    Created,
    Updated,
    Status,
    Stance,
    Directions,
}

impl SortKey {
    pub const ALL: [SortKey; 7] = [
        SortKey::Title,
        SortKey::Year,
        SortKey::Created,
        SortKey::Updated,
        SortKey::Status,
        SortKey::Stance,
        SortKey::Directions,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            SortKey::Title => "title",
            SortKey::Year => "year",
            SortKey::Created => "created",
            SortKey::Updated => "updated",
            SortKey::Status => "status",
            SortKey::Stance => "stance",
            SortKey::Directions => "directions",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL.into_iter().find(|key| key.as_str() == wanted)
    }

    fn column(self) -> &'static str {
        match self {
            SortKey::Title => "o.title_key",
            SortKey::Year => "o.year",
            SortKey::Created => "o.created",
            SortKey::Updated => "o.updated",
            SortKey::Status => "o.status",
            SortKey::Stance => "o.stance",
            SortKey::Directions => "o.directions_text",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FieldFilter {
    pub name: String,
    pub value: FieldValue,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ListQuery {
    pub object_type: Option<ObjectType>,
    pub direction: Option<String>,
    pub tag: Option<String>,
    pub status: Option<String>,
    pub stance: Option<String>,
    pub sort: SortKey,
    pub descending: bool,
    pub limit: u32,
    pub offset: u32,
    pub field_filters: Vec<FieldFilter>,
    pub sort_field: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct TypeCount {
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub count: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ObjectSummary {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub revision: String,
    pub created: String,
    pub updated: String,
    pub fields: FieldMap,
    pub tags: Vec<String>,
    pub preview: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ObjectPage {
    pub items: Vec<ObjectSummary>,
    pub total: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SearchHit {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub snippet: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Backlink {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub kind: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OutgoingLink {
    pub target: String,
    pub resolved: Option<ObjectRef>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Suggestion {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub link_target: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct TagCount {
    pub tag: String,
    pub count: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct VaultCounts {
    pub papers: u64,
    pub concepts: u64,
    pub ideas: u64,
    pub directions: u64,
    pub boards: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct GraphNode {
    pub id: String,
    #[serde(rename = "type")]
    pub object_type: ObjectType,
    pub title: String,
    pub degree: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize)]
pub struct GraphEdge {
    pub source: String,
    pub target: String,
    pub kind: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct GraphData {
    pub nodes: Vec<GraphNode>,
    pub edges: Vec<GraphEdge>,
    pub total_nodes: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct BoardSummary {
    pub name: String,
    pub path: String,
    pub revision: String,
    pub item_count: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct BoardRef {
    pub name: String,
    pub path: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Located {
    pub id: String,
    pub object_type: ObjectType,
    pub title: String,
    pub path: String,
    pub revision: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KnownFile {
    pub path: String,
    pub object_id: Option<String>,
    pub revision: String,
    pub stamp: FileStamp,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BoardItemRecord {
    pub object_id: Option<String>,
    pub file_path: Option<String>,
}

pub struct Index {
    connection: Connection,
}

impl Index {
    pub fn open(path: &Path) -> PlecResult<Self> {
        Self::prepare(Connection::open(path)?)
    }

    pub fn open_in_memory() -> PlecResult<Self> {
        Self::prepare(Connection::open_in_memory()?)
    }

    fn prepare(connection: Connection) -> PlecResult<Self> {
        connection.busy_timeout(Duration::from_secs(15))?;
        connection.pragma_update(None, "journal_mode", "WAL")?;
        connection.pragma_update(None, "synchronous", "NORMAL")?;
        connection.pragma_update(None, "foreign_keys", "ON")?;
        let index = Self { connection };
        index.ensure_schema()?;
        Ok(index)
    }

    fn ensure_schema(&self) -> PlecResult<()> {
        self.connection.execute_batch(
            "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
        )?;
        let version: Option<String> = self
            .connection
            .query_row(
                "SELECT value FROM meta WHERE key = 'schema_version'",
                [],
                |row| row.get(0),
            )
            .optional()?;
        if version.as_deref() != Some(SCHEMA_VERSION) {
            self.batch(|index| {
                index.connection.execute_batch(DROP_SCHEMA)?;
                index.connection.execute_batch(SCHEMA)?;
                index.connection.execute(
                    "INSERT OR REPLACE INTO meta (key, value) VALUES ('schema_version', ?1)",
                    params![SCHEMA_VERSION],
                )?;
                Ok(())
            })?;
        }
        Ok(())
    }

    pub fn batch<T>(&self, work: impl FnOnce(&Index) -> PlecResult<T>) -> PlecResult<T> {
        let transaction = self.connection.unchecked_transaction()?;
        let result = work(self)?;
        transaction.commit()?;
        Ok(result)
    }

    pub fn begin(&self) -> PlecResult<()> {
        Ok(self.connection.execute_batch("BEGIN IMMEDIATE")?)
    }

    pub fn commit(&self) -> PlecResult<()> {
        Ok(self.connection.execute_batch("COMMIT")?)
    }

    pub fn rollback(&self) -> PlecResult<()> {
        Ok(self.connection.execute_batch("ROLLBACK")?)
    }

    pub fn update_stamp(&self, path: &str, stamp: FileStamp) -> PlecResult<()> {
        let key = path.to_lowercase();
        for table in ["objects", "boards"] {
            self.connection
                .prepare_cached(&format!(
                    "UPDATE {table} SET file_size = ?1, file_modified = ?2 WHERE path_key = ?3"
                ))?
                .execute(params![stamp.size, stamp.modified, key])?;
        }
        Ok(())
    }

    pub fn clear(&self) -> PlecResult<()> {
        self.batch(|index| {
            index.connection.execute_batch(
                "DELETE FROM search; DELETE FROM objects; DELETE FROM board_items; DELETE FROM boards;",
            )?;
            Ok(())
        })
    }

    fn atomically(&self, work: impl FnOnce() -> PlecResult<()>) -> PlecResult<()> {
        self.connection.execute_batch("SAVEPOINT plec_write")?;
        match work() {
            Ok(()) => Ok(self.connection.execute_batch("RELEASE plec_write")?),
            Err(error) => {
                let _ = self
                    .connection
                    .execute_batch("ROLLBACK TO plec_write; RELEASE plec_write");
                Err(error)
            }
        }
    }

    pub fn upsert_object(
        &self,
        path: &str,
        revision: &str,
        stamp: FileStamp,
        document: &ObjectDocument,
        definitions: &[FieldDefinition],
    ) -> PlecResult<()> {
        self.atomically(|| self.write_object_rows(path, revision, stamp, document, definitions))
    }

    fn write_object_rows(
        &self,
        path: &str,
        revision: &str,
        stamp: FileStamp,
        document: &ObjectDocument,
        definitions: &[FieldDefinition],
    ) -> PlecResult<()> {
        let path_key = path.to_lowercase();
        let stale_rows = self.rows_blocking_upsert(&document.id, &path_key)?;
        let reused_row = stale_rows
            .iter()
            .find(|(_, id)| *id == document.id)
            .map(|(row_id, _)| *row_id);
        for (row_id, _) in stale_rows {
            self.delete_row(row_id)?;
        }
        let summary_fields = summary_fields(document, definitions);
        let directions = document.list_field("directions");
        self.connection
            .prepare_cached(
                "INSERT INTO objects (row_id, id, object_type, path, path_key, stem_key, title, \
                 title_key, revision, created, updated, status, stance, year, arxiv_id, \
                 directions_text, fields_json, tags_json, preview, file_size, file_modified) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, \
                 ?17, ?18, ?19, ?20, ?21)",
            )?
            .execute(params![
                reused_row,
                document.id,
                document.object_type.as_str(),
                path,
                path_key,
                normalize_key(stem_of(path)),
                document.title,
                normalize_key(&document.title),
                revision,
                document.created,
                document.updated,
                document.text_field("status"),
                document.text_field("stance"),
                document.integer_field("year"),
                document.text_field("arxiv_id"),
                normalize_key(&directions.join(", ")),
                serde_json::to_string(&summary_fields)?,
                serde_json::to_string(&document.tags)?,
                preview_of(document, definitions),
                stamp.size,
                stamp.modified,
            ])?;
        let row_id = self.connection.last_insert_rowid();
        self.insert_names(row_id, path, document)?;
        self.insert_tags(row_id, document)?;
        self.insert_directions(row_id, directions)?;
        self.insert_links(row_id, document)?;
        self.insert_relations(row_id, document)?;
        self.connection
            .prepare_cached(
                "INSERT INTO search (rowid, title, details, body) VALUES (?1, ?2, ?3, ?4)",
            )?
            .execute(params![
                row_id,
                document.title,
                searchable_details(document),
                document.body
            ])?;
        Ok(())
    }

    fn rows_blocking_upsert(&self, id: &str, path_key: &str) -> PlecResult<Vec<(i64, String)>> {
        let mut statement = self
            .connection
            .prepare_cached("SELECT row_id, id FROM objects WHERE id = ?1 OR path_key = ?2")?;
        let rows =
            statement.query_map(params![id, path_key], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    fn delete_row(&self, row_id: i64) -> PlecResult<()> {
        self.connection
            .prepare_cached("DELETE FROM search WHERE rowid = ?1")?
            .execute(params![row_id])?;
        self.connection
            .prepare_cached("DELETE FROM objects WHERE row_id = ?1")?
            .execute(params![row_id])?;
        Ok(())
    }

    fn insert_names(&self, row_id: i64, path: &str, document: &ObjectDocument) -> PlecResult<()> {
        let mut statement = self
            .connection
            .prepare_cached("INSERT INTO names (object_row, name_key, rank) VALUES (?1, ?2, ?3)")?;
        let stem_key = normalize_key(stem_of(path));
        let title_key = normalize_key(&document.title);
        statement.execute(params![row_id, stem_key, NAME_RANK_STEM])?;
        statement.execute(params![row_id, qualified_name_key(path), NAME_RANK_STEM])?;
        if title_key != stem_key {
            statement.execute(params![row_id, title_key, NAME_RANK_TITLE])?;
        }
        for alias in document.list_field("aliases") {
            let alias_key = normalize_key(alias);
            if alias_key != stem_key && alias_key != title_key {
                statement.execute(params![row_id, alias_key, NAME_RANK_ALIAS])?;
            }
        }
        Ok(())
    }

    fn insert_tags(&self, row_id: i64, document: &ObjectDocument) -> PlecResult<()> {
        let mut statement = self
            .connection
            .prepare_cached("INSERT INTO tags (object_row, tag, tag_key) VALUES (?1, ?2, ?3)")?;
        for tag in &document.tags {
            statement.execute(params![row_id, tag, normalize_key(tag)])?;
        }
        Ok(())
    }

    fn insert_directions(&self, row_id: i64, directions: &[String]) -> PlecResult<()> {
        let mut statement = self
            .connection
            .prepare_cached("INSERT INTO directions (object_row, direction_key) VALUES (?1, ?2)")?;
        for direction in directions {
            statement.execute(params![row_id, normalize_key(direction)])?;
        }
        Ok(())
    }

    fn insert_links(&self, row_id: i64, document: &ObjectDocument) -> PlecResult<()> {
        if !document.body.contains("[[") {
            return Ok(());
        }
        let mut statement = self.connection.prepare_cached(
            "INSERT INTO links (object_row, target_key, target_text) VALUES (?1, ?2, ?3)",
        )?;
        let mut seen: Vec<String> = Vec::new();
        for link in extract_wikilinks(&document.body) {
            let key = normalize_key(&link.target);
            if !seen.contains(&key) {
                statement.execute(params![row_id, key, link.target])?;
                seen.push(key);
            }
        }
        Ok(())
    }

    fn insert_relations(&self, row_id: i64, document: &ObjectDocument) -> PlecResult<()> {
        let mut statement = self.connection.prepare_cached(
            "INSERT INTO relations (object_row, relation_type, target_id) VALUES (?1, ?2, ?3)",
        )?;
        for relation in &document.relations {
            statement.execute(params![
                row_id,
                relation.relation_type.as_str(),
                relation.target_id
            ])?;
        }
        Ok(())
    }

    pub fn remove_object_at(&self, path: &str) -> PlecResult<Option<String>> {
        let found: Option<(i64, String)> = self
            .connection
            .prepare_cached("SELECT row_id, id FROM objects WHERE path_key = ?1")?
            .query_row(params![path.to_lowercase()], |row| {
                Ok((row.get(0)?, row.get(1)?))
            })
            .optional()?;
        match found {
            Some((row_id, id)) => {
                self.delete_row(row_id)?;
                Ok(Some(id))
            }
            None => Ok(None),
        }
    }

    pub fn locate(&self, id: &str) -> PlecResult<Option<Located>> {
        self.locate_where("id = ?1", id)
    }

    pub fn locate_at(&self, path: &str) -> PlecResult<Option<Located>> {
        self.locate_where("path_key = ?1", &path.to_lowercase())
    }

    fn locate_where(&self, condition: &str, value: &str) -> PlecResult<Option<Located>> {
        let sql =
            format!("SELECT id, object_type, title, path, revision FROM objects WHERE {condition}");
        Ok(self
            .connection
            .prepare_cached(&sql)?
            .query_row(params![value], |row| {
                Ok(Located {
                    id: row.get(0)?,
                    object_type: object_type_from(row, 1)?,
                    title: row.get(2)?,
                    path: row.get(3)?,
                    revision: row.get(4)?,
                })
            })
            .optional()?)
    }

    pub fn is_path_taken(&self, path: &str) -> PlecResult<bool> {
        let key = path.to_lowercase();
        Ok(self
            .connection
            .prepare_cached(
                "SELECT 1 FROM objects WHERE path_key = ?1 \
                 UNION ALL SELECT 1 FROM boards WHERE path_key = ?1",
            )?
            .exists(params![key])?)
    }

    pub fn known_files(&self) -> PlecResult<Vec<KnownFile>> {
        let mut statement = self.connection.prepare(
            "SELECT path, id, revision, file_size, file_modified FROM objects \
             UNION ALL SELECT path, NULL, revision, file_size, file_modified FROM boards",
        )?;
        let rows = statement.query_map([], |row| {
            Ok(KnownFile {
                path: row.get(0)?,
                object_id: row.get(1)?,
                revision: row.get(2)?,
                stamp: FileStamp {
                    size: row.get(3)?,
                    modified: row.get(4)?,
                },
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn find_by_arxiv_id(&self, arxiv_id: &str) -> PlecResult<Option<String>> {
        Ok(self
            .connection
            .prepare_cached("SELECT id FROM objects WHERE arxiv_id = ?1 ORDER BY row_id LIMIT 1")?
            .query_row(params![arxiv_id], |row| row.get(0))
            .optional()?)
    }

    pub fn find_by_doi(&self, doi: &str) -> PlecResult<Option<String>> {
        Ok(self
            .connection
            .prepare_cached(
                "SELECT id FROM objects WHERE object_type = 'paper' \
                 AND lower(json_extract(fields_json, '$.doi')) = ?1 ORDER BY row_id LIMIT 1",
            )?
            .query_row(params![doi.trim().to_lowercase()], |row| row.get(0))
            .optional()?)
    }

    pub fn find_paper_by_title(&self, title: &str) -> PlecResult<Option<String>> {
        Ok(self
            .connection
            .prepare_cached(
                "SELECT id FROM objects WHERE object_type = 'paper' AND title_key = ?1 \
                 ORDER BY row_id LIMIT 1",
            )?
            .query_row(params![normalize_key(title)], |row| row.get(0))
            .optional()?)
    }

    pub fn ids_by_title(&self, object_type: &ObjectType) -> PlecResult<Vec<String>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT id FROM objects WHERE object_type = ?1 ORDER BY title_key, row_id",
        )?;
        let ids = statement
            .query_map(params![object_type.as_str()], |row| row.get(0))?
            .collect::<Result<Vec<String>, _>>()?;
        Ok(ids)
    }

    pub fn list(&self, query: &ListQuery) -> PlecResult<ObjectPage> {
        let mut conditions: Vec<&str> = Vec::new();
        let mut values: Vec<SqlValue> = Vec::new();
        if let Some(object_type) = &query.object_type {
            conditions.push("o.object_type = ?");
            values.push(SqlValue::from(object_type.as_str().to_owned()));
        }
        if let Some(status) = &query.status {
            conditions.push("o.status = ?");
            values.push(SqlValue::from(status.trim().to_lowercase()));
        }
        if let Some(stance) = &query.stance {
            conditions.push("o.stance = ?");
            values.push(SqlValue::from(stance.trim().to_lowercase()));
        }
        if let Some(tag) = &query.tag {
            conditions.push(
                "EXISTS (SELECT 1 FROM tags t WHERE t.object_row = o.row_id AND t.tag_key = ?)",
            );
            values.push(SqlValue::from(normalize_key(tag.trim_start_matches('#'))));
        }
        if let Some(direction) = &query.direction {
            conditions.push(
                "EXISTS (SELECT 1 FROM directions d WHERE d.object_row = o.row_id AND \
                 (d.direction_key = ? OR d.direction_key IN (SELECT n.name_key FROM names n \
                 JOIN objects t ON t.row_id = n.object_row \
                 WHERE t.id = ? AND t.object_type = 'direction')))",
            );
            values.push(SqlValue::from(normalize_key(direction)));
            values.push(SqlValue::from(direction.trim().to_owned()));
        }
        for filter in &query.field_filters {
            if !is_identifier(&filter.name) {
                return Err(crate::error::PlecError::invalid(format!(
                    "'{}' is not a field name",
                    filter.name
                )));
            }
            let path = field_path(&filter.name);
            match &filter.value {
                FieldValue::List(items) => {
                    for item in items {
                        conditions.push(
                            "EXISTS (SELECT 1 FROM json_each(o.fields_json, ?) j \
                             WHERE lower(j.value) = lower(?))",
                        );
                        values.push(SqlValue::from(path.clone()));
                        values.push(SqlValue::from(item.trim().to_owned()));
                    }
                }
                FieldValue::Text(text) | FieldValue::Date(text) => {
                    conditions.push(
                        "EXISTS (SELECT 1 FROM json_each(o.fields_json, ?) j \
                         WHERE j.type = 'text' AND lower(j.value) = lower(?))",
                    );
                    values.push(SqlValue::from(path));
                    values.push(SqlValue::from(text.trim().to_owned()));
                }
                FieldValue::Bool(flag) => {
                    conditions.push("coalesce(json_extract(o.fields_json, ?), 0) = ?");
                    values.push(SqlValue::from(path));
                    values.push(SqlValue::from(i64::from(*flag)));
                }
                FieldValue::Integer(number) => {
                    conditions.push("json_extract(o.fields_json, ?) = ?");
                    values.push(SqlValue::from(path));
                    values.push(SqlValue::from(*number));
                }
                FieldValue::Number(number) => {
                    conditions.push("json_extract(o.fields_json, ?) = ?");
                    values.push(SqlValue::from(path));
                    values.push(SqlValue::from(*number));
                }
            }
        }
        let filter = if conditions.is_empty() {
            String::new()
        } else {
            format!("WHERE {}", conditions.join(" AND "))
        };
        let total = self.connection.query_row(
            &format!("SELECT COUNT(*) FROM objects o {filter}"),
            params_from_iter(values.iter()),
            |row| count_from(row, 0),
        )?;
        let direction = if query.descending { "DESC" } else { "ASC" };
        let limit = if query.limit == 0 {
            -1
        } else {
            i64::from(query.limit)
        };
        let sort_column = match &query.sort_field {
            Some(name) if is_identifier(name) => {
                values.push(SqlValue::from(field_path(name)));
                values.push(SqlValue::from(field_path(name)));
                "json_extract(o.fields_json, ?)"
            }
            Some(name) => {
                return Err(crate::error::PlecError::invalid(format!(
                    "'{name}' is not a field name"
                )));
            }
            None => query.sort.column(),
        };
        let sql = format!(
            "SELECT {SUMMARY_COLUMNS} FROM objects o {filter} \
             ORDER BY {sort_column} IS NULL, {sort_column} {direction}, o.title_key ASC, \
             o.row_id ASC LIMIT ? OFFSET ?",
        );
        values.push(SqlValue::from(limit));
        values.push(SqlValue::from(i64::from(query.offset)));
        let mut statement = self.connection.prepare_cached(&sql)?;
        let rows = statement.query_map(params_from_iter(values.iter()), summary_from)?;
        Ok(ObjectPage {
            items: rows.collect::<Result<_, _>>()?,
            total,
        })
    }

    pub fn summary(&self, id: &str) -> PlecResult<Option<ObjectSummary>> {
        let sql = format!("SELECT {SUMMARY_COLUMNS} FROM objects o WHERE o.id = ?1");
        Ok(self
            .connection
            .prepare_cached(&sql)?
            .query_row(params![id], summary_from)
            .optional()?)
    }

    pub fn search(
        &self,
        text: &str,
        object_types: &[ObjectType],
        limit: u32,
    ) -> PlecResult<Vec<SearchHit>> {
        self.search_matching(fts_expression(text, " "), object_types, limit)
    }

    pub fn search_any(
        &self,
        text: &str,
        object_types: &[ObjectType],
        limit: u32,
    ) -> PlecResult<Vec<SearchHit>> {
        self.search_matching(fts_expression(text, " OR "), object_types, limit)
    }

    pub fn link_target(&self, id: &str) -> PlecResult<Option<String>> {
        let found: Option<(String, i64)> = self
            .connection
            .prepare_cached(
                "SELECT o.path, (SELECT COUNT(*) FROM objects s WHERE s.stem_key = o.stem_key) \
                 FROM objects o WHERE o.id = ?1",
            )?
            .query_row(params![id], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        Ok(found.map(|(path, sharing)| {
            if sharing > 1 {
                qualified_name(&path).to_owned()
            } else {
                stem_of(&path).to_owned()
            }
        }))
    }

    fn search_matching(
        &self,
        expression: Option<String>,
        object_types: &[ObjectType],
        limit: u32,
    ) -> PlecResult<Vec<SearchHit>> {
        let Some(expression) = expression else {
            return Ok(Vec::new());
        };
        let mut values: Vec<SqlValue> = vec![SqlValue::from(expression)];
        let type_filter = if object_types.is_empty() {
            String::new()
        } else {
            let placeholders = vec!["?"; object_types.len()].join(", ");
            values.extend(
                object_types
                    .iter()
                    .map(|object_type| SqlValue::from(object_type.as_str().to_owned())),
            );
            format!("AND o.object_type IN ({placeholders})")
        };
        values.push(SqlValue::from(i64::from(limit.max(1))));
        let sql = format!(
            "SELECT o.id, o.object_type, o.title, o.path, \
             snippet(search, -1, '', '', '…', 18) \
             FROM search JOIN objects o ON o.row_id = search.rowid \
             WHERE search MATCH ? {type_filter} \
             ORDER BY bm25(search, 8.0, 3.0, 1.0), o.title_key LIMIT ?"
        );
        let mut statement = self.connection.prepare_cached(&sql)?;
        let rows = statement.query_map(params_from_iter(values.iter()), |row| {
            Ok(SearchHit {
                id: row.get(0)?,
                object_type: object_type_from(row, 1)?,
                title: row.get(2)?,
                path: row.get(3)?,
                snippet: row.get(4)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn suggest(&self, text: &str, limit: u32) -> PlecResult<Vec<Suggestion>> {
        let key = normalize_key(text);
        let limit = i64::from(limit.max(1));
        let to_suggestion = |row: &Row<'_>| {
            let path: String = row.get(3)?;
            let objects_sharing_stem: i64 = row.get(4)?;
            let link_target = if objects_sharing_stem > 1 {
                qualified_name(&path).to_owned()
            } else {
                stem_of(&path).to_owned()
            };
            Ok(Suggestion {
                id: row.get(0)?,
                object_type: object_type_from(row, 1)?,
                title: row.get(2)?,
                link_target,
            })
        };
        if key.is_empty() {
            let mut statement = self.connection.prepare_cached(
                "SELECT o.id, o.object_type, o.title, o.path, \
                 (SELECT COUNT(*) FROM objects s WHERE s.stem_key = o.stem_key) \
                 FROM objects o ORDER BY o.updated DESC, o.title_key LIMIT ?1",
            )?;
            let rows = statement.query_map(params![limit], to_suggestion)?;
            return Ok(rows.collect::<Result<_, _>>()?);
        }
        let escaped = escape_like(&key);
        let mut statement = self.connection.prepare_cached(
            "SELECT o.id, o.object_type, o.title, o.path, \
             (SELECT COUNT(*) FROM objects s WHERE s.stem_key = o.stem_key), \
             MIN(CASE WHEN n.name_key LIKE ?1 ESCAPE '\\' THEN 0 ELSE 1 END) AS distance \
             FROM names n JOIN objects o ON o.row_id = n.object_row \
             WHERE n.name_key LIKE ?2 ESCAPE '\\' \
             GROUP BY o.row_id ORDER BY distance, length(o.title_key), o.title_key LIMIT ?3",
        )?;
        let rows = statement.query_map(
            params![format!("{escaped}%"), format!("%{escaped}%"), limit],
            to_suggestion,
        )?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn resolve_name(&self, name: &str) -> PlecResult<Option<ObjectRef>> {
        Ok(self
            .connection
            .prepare_cached(
                "SELECT o.id, o.object_type, o.title FROM names n \
                 JOIN objects o ON o.row_id = n.object_row \
                 WHERE n.name_key = ?1 ORDER BY n.rank, n.object_row LIMIT 1",
            )?
            .query_row(params![normalize_key(name)], object_ref_from)
            .optional()?)
    }

    pub fn object_ref(&self, id: &str) -> PlecResult<Option<ObjectRef>> {
        Ok(self
            .connection
            .prepare_cached("SELECT id, object_type, title FROM objects WHERE id = ?1")?
            .query_row(params![id], object_ref_from)
            .optional()?)
    }

    pub fn outgoing_links(&self, id: &str) -> PlecResult<Vec<OutgoingLink>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT l.target_text FROM links l JOIN objects o ON o.row_id = l.object_row \
             WHERE o.id = ?1 ORDER BY l.rowid",
        )?;
        let targets: Vec<String> = statement
            .query_map(params![id], |row| row.get(0))?
            .collect::<Result<_, _>>()?;
        targets
            .into_iter()
            .map(|target| {
                Ok(OutgoingLink {
                    resolved: self.resolve_name(&target)?,
                    target,
                })
            })
            .collect()
    }

    pub fn backlinks(&self, id: &str) -> PlecResult<Vec<Backlink>> {
        let target: Option<(i64, String)> = self
            .connection
            .prepare_cached("SELECT row_id, object_type FROM objects WHERE id = ?1")?
            .query_row(params![id], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        let Some((row_id, object_type)) = target else {
            return Ok(Vec::new());
        };
        let mut backlinks = self.collect_backlinks(
            "SELECT DISTINCT s.id, s.object_type, s.title, 'link' FROM links l \
             JOIN objects s ON s.row_id = l.object_row \
             WHERE l.target_key IN (SELECT name_key FROM names WHERE object_row = ?1) \
             AND s.row_id != ?1 \
             AND (SELECT n.object_row FROM names n WHERE n.name_key = l.target_key \
                  ORDER BY n.rank, n.object_row LIMIT 1) = ?1 \
             ORDER BY s.title_key",
            params![row_id],
        )?;
        backlinks.extend(self.collect_backlinks(
            "SELECT s.id, s.object_type, s.title, r.relation_type FROM relations r \
             JOIN objects s ON s.row_id = r.object_row \
             WHERE r.target_id = ?1 ORDER BY s.title_key",
            params![id],
        )?);
        if object_type == ObjectType::DIRECTION.as_str() {
            backlinks.extend(self.collect_backlinks(
                "SELECT DISTINCT s.id, s.object_type, s.title, 'direction' FROM directions d \
                 JOIN objects s ON s.row_id = d.object_row \
                 WHERE d.direction_key IN (SELECT name_key FROM names WHERE object_row = ?1) \
                 AND s.row_id != ?1 ORDER BY s.title_key",
                params![row_id],
            )?);
        }
        Ok(backlinks)
    }

    fn collect_backlinks(
        &self,
        sql: &str,
        parameters: impl rusqlite::Params,
    ) -> PlecResult<Vec<Backlink>> {
        let mut statement = self.connection.prepare_cached(sql)?;
        let rows = statement.query_map(parameters, |row| {
            Ok(Backlink {
                id: row.get(0)?,
                object_type: object_type_from(row, 1)?,
                title: row.get(2)?,
                kind: row.get(3)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn sources_linking_to(&self, name_keys: &[String]) -> PlecResult<Vec<Located>> {
        self.sources_matching("links", "target_key", name_keys)
    }

    pub fn sources_in_directions(&self, name_keys: &[String]) -> PlecResult<Vec<Located>> {
        self.sources_matching("directions", "direction_key", name_keys)
    }

    fn sources_matching(
        &self,
        table: &str,
        column: &str,
        name_keys: &[String],
    ) -> PlecResult<Vec<Located>> {
        if name_keys.is_empty() {
            return Ok(Vec::new());
        }
        let placeholders = vec!["?"; name_keys.len()].join(", ");
        let sql = format!(
            "SELECT DISTINCT o.id, o.object_type, o.title, o.path, o.revision FROM {table} x \
             JOIN objects o ON o.row_id = x.object_row WHERE x.{column} IN ({placeholders})"
        );
        let mut statement = self.connection.prepare(&sql)?;
        let rows = statement.query_map(params_from_iter(name_keys.iter()), |row| {
            Ok(Located {
                id: row.get(0)?,
                object_type: object_type_from(row, 1)?,
                title: row.get(2)?,
                path: row.get(3)?,
                revision: row.get(4)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    fn graph_edges(&self, sql: &str) -> PlecResult<Vec<GraphEdge>> {
        let mut statement = self.connection.prepare_cached(sql)?;
        let rows = statement.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, Option<String>>(1)?,
                row.get::<_, String>(2)?,
            ))
        })?;
        let mut edges = Vec::new();
        for row in rows {
            let (source, target, kind) = row?;
            if let Some(target) = target
                && target != source
            {
                edges.push(GraphEdge {
                    source,
                    target,
                    kind,
                });
            }
        }
        Ok(edges)
    }

    fn all_graph_edges(&self) -> PlecResult<Vec<GraphEdge>> {
        let mut edges = self.graph_edges(
            "SELECT s.id, (SELECT o.id FROM names n JOIN objects o ON o.row_id = n.object_row \
             WHERE n.name_key = l.target_key ORDER BY n.rank, n.object_row LIMIT 1), 'link' \
             FROM links l JOIN objects s ON s.row_id = l.object_row",
        )?;
        edges.extend(self.graph_edges(
            "SELECT s.id, (SELECT t.id FROM objects t WHERE t.id = r.target_id), r.relation_type \
             FROM relations r JOIN objects s ON s.row_id = r.object_row",
        )?);
        edges.extend(self.graph_edges(
            "SELECT s.id, (SELECT o.id FROM names n JOIN objects o ON o.row_id = n.object_row \
             WHERE n.name_key = d.direction_key AND o.object_type = 'direction' \
             ORDER BY n.rank, n.object_row LIMIT 1), 'direction' \
             FROM directions d JOIN objects s ON s.row_id = d.object_row",
        )?);
        let mut seen = std::collections::HashSet::new();
        edges.retain(|edge| {
            let (low, high) = if edge.source <= edge.target {
                (&edge.source, &edge.target)
            } else {
                (&edge.target, &edge.source)
            };
            seen.insert((low.clone(), high.clone(), edge.kind.clone()))
        });
        Ok(edges)
    }

    fn graph_nodes(
        &self,
        edges: &[GraphEdge],
        wanted: Option<&std::collections::HashSet<&str>>,
    ) -> PlecResult<Vec<GraphNode>> {
        let mut degrees: std::collections::HashMap<&str, u32> = std::collections::HashMap::new();
        for edge in edges {
            *degrees.entry(edge.source.as_str()).or_default() += 1;
            *degrees.entry(edge.target.as_str()).or_default() += 1;
        }
        let mut statement = self
            .connection
            .prepare_cached("SELECT id, object_type, title FROM objects ORDER BY title_key, id")?;
        let rows = statement.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                object_type_from(row, 1)?,
                row.get::<_, String>(2)?,
            ))
        })?;
        let mut nodes: Vec<GraphNode> = Vec::new();
        for row in rows {
            let (id, object_type, title) = row?;
            if wanted.is_some_and(|wanted| !wanted.contains(id.as_str())) {
                continue;
            }
            let degree = degrees.get(id.as_str()).copied().unwrap_or(0);
            nodes.push(GraphNode {
                id,
                object_type,
                title,
                degree,
            });
        }
        Ok(nodes)
    }

    pub fn graph(&self, node_limit: u32) -> PlecResult<GraphData> {
        let mut edges = self.all_graph_edges()?;
        let mut nodes = self.graph_nodes(&edges, None)?;
        let total_nodes = nodes.len() as u64;
        if node_limit > 0 && nodes.len() > node_limit as usize {
            nodes.sort_by_key(|node| std::cmp::Reverse(node.degree));
            nodes.truncate(node_limit as usize);
            let kept: std::collections::HashSet<&str> =
                nodes.iter().map(|node| node.id.as_str()).collect();
            edges.retain(|edge| {
                kept.contains(edge.source.as_str()) && kept.contains(edge.target.as_str())
            });
        }
        Ok(GraphData {
            nodes,
            edges,
            total_nodes,
        })
    }

    pub fn local_graph(&self, id: &str) -> PlecResult<GraphData> {
        let mut edges = self.all_graph_edges()?;
        let mut members: std::collections::HashSet<&str> = std::collections::HashSet::new();
        members.insert(id);
        for edge in &edges {
            if edge.source == id {
                members.insert(edge.target.as_str());
            } else if edge.target == id {
                members.insert(edge.source.as_str());
            }
        }
        let nodes = self.graph_nodes(&edges, Some(&members))?;
        let present: std::collections::HashSet<String> =
            nodes.iter().map(|node| node.id.clone()).collect();
        edges.retain(|edge| present.contains(&edge.source) && present.contains(&edge.target));
        Ok(GraphData {
            total_nodes: nodes.len() as u64,
            nodes,
            edges,
        })
    }

    pub fn tags(&self) -> PlecResult<Vec<TagCount>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT MIN(tag), COUNT(*) FROM tags GROUP BY tag_key \
             ORDER BY COUNT(*) DESC, tag_key",
        )?;
        let rows = statement.query_map([], |row| {
            Ok(TagCount {
                tag: row.get(0)?,
                count: count_from(row, 1)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn counts(&self) -> PlecResult<VaultCounts> {
        let mut counts = VaultCounts::default();
        let mut statement = self
            .connection
            .prepare_cached("SELECT object_type, COUNT(*) FROM objects GROUP BY object_type")?;
        let rows = statement.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, count_from(row, 1)?))
        })?;
        for row in rows {
            let (object_type, count) = row?;
            match ObjectType::parse(&object_type).and_then(|parsed| parsed.builtin()) {
                Some(BuiltinKind::Paper) => counts.papers = count,
                Some(BuiltinKind::Concept) => counts.concepts = count,
                Some(BuiltinKind::Idea) => counts.ideas = count,
                Some(BuiltinKind::Direction) => counts.directions = count,
                None => {}
            }
        }
        counts.boards = self
            .connection
            .query_row("SELECT COUNT(*) FROM boards", [], |row| count_from(row, 0))?;
        Ok(counts)
    }

    pub fn type_counts(&self) -> PlecResult<Vec<TypeCount>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT object_type, COUNT(*) FROM objects GROUP BY object_type ORDER BY object_type",
        )?;
        let rows = statement.query_map([], |row| {
            Ok(TypeCount {
                object_type: object_type_from(row, 0)?,
                count: count_from(row, 1)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn upsert_board(
        &self,
        path: &str,
        revision: &str,
        stamp: FileStamp,
        items: &[BoardItemRecord],
    ) -> PlecResult<()> {
        self.atomically(|| self.write_board_rows(path, revision, stamp, items))
    }

    pub fn board_at(&self, path: &str) -> PlecResult<Option<BoardSummary>> {
        Ok(self
            .connection
            .prepare_cached(
                "SELECT name, path, revision, item_count FROM boards WHERE path_key = ?1",
            )?
            .query_row(params![path.to_lowercase()], |row| {
                Ok(BoardSummary {
                    name: row.get(0)?,
                    path: row.get(1)?,
                    revision: row.get(2)?,
                    item_count: count_from(row, 3)?,
                })
            })
            .optional()?)
    }

    fn write_board_rows(
        &self,
        path: &str,
        revision: &str,
        stamp: FileStamp,
        items: &[BoardItemRecord],
    ) -> PlecResult<()> {
        self.remove_board_at(path)?;
        self.connection
            .prepare_cached(
                "INSERT INTO boards (path, path_key, name, revision, item_count, file_size, \
                 file_modified) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            )?
            .execute(params![
                path,
                path.to_lowercase(),
                stem_of(path),
                revision,
                items.len() as i64,
                stamp.size,
                stamp.modified
            ])?;
        let mut statement = self.connection.prepare_cached(
            "INSERT INTO board_items (board_path, object_id, file_path) VALUES (?1, ?2, ?3)",
        )?;
        for item in items
            .iter()
            .filter(|item| item.object_id.is_some() || item.file_path.is_some())
        {
            statement.execute(params![path, item.object_id, item.file_path])?;
        }
        Ok(())
    }

    pub fn remove_board_at(&self, path: &str) -> PlecResult<bool> {
        let removed = self
            .connection
            .prepare_cached("DELETE FROM boards WHERE path_key = ?1")?
            .execute(params![path.to_lowercase()])?;
        Ok(removed > 0)
    }

    pub fn boards(&self) -> PlecResult<Vec<BoardSummary>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT name, path, revision, item_count FROM boards ORDER BY name COLLATE NOCASE",
        )?;
        let rows = statement.query_map([], |row| {
            Ok(BoardSummary {
                name: row.get(0)?,
                path: row.get(1)?,
                revision: row.get(2)?,
                item_count: count_from(row, 3)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn boards_containing(
        &self,
        object_id: &str,
        object_path: &str,
    ) -> PlecResult<Vec<BoardRef>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT DISTINCT b.name, b.path FROM board_items i JOIN boards b ON b.path = i.board_path \
             WHERE i.object_id = ?1 OR i.file_path = ?2 ORDER BY b.name COLLATE NOCASE",
        )?;
        let rows = statement.query_map(params![object_id, object_path], |row| {
            Ok(BoardRef {
                name: row.get(0)?,
                path: row.get(1)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }
}

pub fn qualified_name(path: &str) -> &str {
    path.rsplit_once('.').map_or(path, |(name, _)| name)
}

pub fn qualified_name_key(path: &str) -> String {
    normalize_key(qualified_name(path))
}

fn count_from(row: &Row<'_>, column: usize) -> rusqlite::Result<u64> {
    row.get::<_, i64>(column)
        .map(|count| u64::try_from(count).unwrap_or(0))
}

fn object_type_from(row: &Row<'_>, column: usize) -> rusqlite::Result<ObjectType> {
    let text: String = row.get(column)?;
    ObjectType::parse(&text).ok_or_else(|| {
        rusqlite::Error::FromSqlConversionFailure(
            column,
            rusqlite::types::Type::Text,
            format!("unknown object type '{text}'").into(),
        )
    })
}

fn object_ref_from(row: &Row<'_>) -> rusqlite::Result<ObjectRef> {
    Ok(ObjectRef {
        id: row.get(0)?,
        object_type: object_type_from(row, 1)?,
        title: row.get(2)?,
    })
}

fn summary_from(row: &Row<'_>) -> rusqlite::Result<ObjectSummary> {
    let fields_json: String = row.get(7)?;
    let tags_json: String = row.get(8)?;
    Ok(ObjectSummary {
        id: row.get(0)?,
        object_type: object_type_from(row, 1)?,
        title: row.get(2)?,
        path: row.get(3)?,
        revision: row.get(4)?,
        created: row.get(5)?,
        updated: row.get(6)?,
        fields: serde_json::from_str(&fields_json).unwrap_or_default(),
        tags: serde_json::from_str(&tags_json).unwrap_or_default(),
        preview: row.get(9)?,
    })
}

fn field_path(name: &str) -> String {
    format!("$.\"{name}\"")
}

fn summary_fields(document: &ObjectDocument, definitions: &[FieldDefinition]) -> FieldMap {
    definitions
        .iter()
        .filter(|definition| definition.kind != FieldKind::LongText)
        .filter_map(|definition| {
            document
                .fields
                .get(&definition.name)
                .map(|value| (definition.name.clone(), value.clone()))
        })
        .collect()
}

fn preview_of(document: &ObjectDocument, definitions: &[FieldDefinition]) -> String {
    let from_body = plain_text_preview(&document.body, PREVIEW_CHARACTERS);
    if !from_body.is_empty() {
        return from_body;
    }
    definitions
        .iter()
        .filter(|definition| definition.kind == FieldKind::LongText)
        .find_map(|definition| document.text_field(&definition.name))
        .map(|text| {
            truncate_characters(
                &text.split_whitespace().collect::<Vec<_>>().join(" "),
                PREVIEW_CHARACTERS,
            )
        })
        .unwrap_or_default()
}

fn searchable_details(document: &ObjectDocument) -> String {
    let mut details: Vec<String> = document
        .fields
        .values()
        .map(FieldValue::searchable_text)
        .collect();
    details.extend(document.tags.iter().cloned());
    details.join("\n")
}

fn fts_expression(text: &str, joiner: &str) -> Option<String> {
    let terms: Vec<String> = text
        .split(|character: char| !character.is_alphanumeric())
        .filter(|term| !term.is_empty())
        .map(|term| format!("\"{term}\"*"))
        .collect();
    (!terms.is_empty()).then(|| terms.join(joiner))
}

fn escape_like(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for character in text.chars() {
        if matches!(character, '%' | '_' | '\\') {
            escaped.push('\\');
        }
        escaped.push(character);
    }
    escaped
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Relation, RelationType};

    fn document(id: &str, object_type: ObjectType, title: &str, body: &str) -> ObjectDocument {
        let mut fields = FieldMap::new();
        crate::schema::apply_default_choices(&object_type, &mut fields);
        ObjectDocument {
            id: id.to_owned(),
            object_type,
            title: title.to_owned(),
            tags: Vec::new(),
            created: "2026-01-01T00:00:00Z".to_owned(),
            updated: "2026-01-01T00:00:00Z".to_owned(),
            relations: Vec::new(),
            fields,
            extra: serde_yaml::Mapping::new(),
            body: body.to_owned(),
        }
    }

    fn insert(index: &Index, document: &ObjectDocument) {
        let space = crate::space::research_description();
        let folder = space.folder_of(&document.object_type).expect("folder");
        let path = format!("{folder}/{}.md", document.title);
        index
            .upsert_object(
                &path,
                "rev",
                FileStamp::default(),
                document,
                space.fields_of(&document.object_type),
            )
            .expect("upsert");
    }

    fn sample_index() -> Index {
        let index = Index::open_in_memory().expect("open");
        let mut collapse = document(
            "c1",
            ObjectType::CONCEPT,
            "Mode Collapse",
            "Loss of diversity in generated samples.",
        );
        collapse
            .fields
            .insert("aliases".into(), FieldValue::List(vec!["Collapse".into()]));
        collapse.tags = vec!["Diversity".into()];
        insert(&index, &collapse);

        let mut paper = document(
            "p1",
            ObjectType::PAPER,
            "Homogenization in LLM outputs",
            "Builds on [[Mode Collapse]] and [[collapse|the alias]]. Mentions [[Unknown Thing]].",
        );
        paper
            .fields
            .insert("year".into(), FieldValue::Integer(2024));
        paper.fields.insert(
            "directions".into(),
            FieldValue::List(vec!["AI Homogenization".into()]),
        );
        paper
            .fields
            .insert("stance".into(), FieldValue::Text("supports".into()));
        paper.fields.insert(
            "abstract".into(),
            FieldValue::Text("We study гомогенизация of outputs.".into()),
        );
        paper.tags = vec!["diversity".into(), "llm".into()];
        paper.relations = vec![Relation {
            relation_type: RelationType::Supports,
            target_id: "i1".into(),
        }];
        insert(&index, &paper);

        let mut older = document("p2", ObjectType::PAPER, "Active learning survey", "");
        older
            .fields
            .insert("year".into(), FieldValue::Integer(2019));
        insert(&index, &older);

        insert(
            &index,
            &document(
                "i1",
                ObjectType::IDEA,
                "Main hypothesis",
                "Collect rare strategies.",
            ),
        );
        insert(
            &index,
            &document("d1", ObjectType::DIRECTION, "AI Homogenization", ""),
        );
        index
    }

    #[test]
    fn full_text_search_finds_title_body_and_fields() {
        let index = sample_index();
        let by_title = index.search("homogeniz", &[], 10).expect("search");
        let title_hits: Vec<&str> = by_title.iter().map(|hit| hit.id.as_str()).collect();
        assert!(title_hits.contains(&"p1") && title_hits.contains(&"d1"));
        let papers_only = index
            .search("homogeniz", &[ObjectType::PAPER], 10)
            .expect("search");
        assert_eq!(papers_only[0].id, "p1");
        let by_body = index.search("rare strategies", &[], 10).expect("search");
        assert_eq!(by_body.len(), 1);
        assert_eq!(by_body[0].id, "i1");
        let by_field = index.search("гомогенизация", &[], 10).expect("search");
        assert_eq!(by_field[0].id, "p1");
        let by_tag = index.search("llm", &[], 10).expect("search");
        assert_eq!(by_tag[0].id, "p1");
    }

    #[test]
    fn search_respects_type_filter_and_odd_input() {
        let index = sample_index();
        let concepts = index
            .search("collapse", &[ObjectType::CONCEPT], 10)
            .expect("search");
        assert_eq!(concepts.len(), 1);
        assert_eq!(concepts[0].id, "c1");
        assert!(
            index
                .search("\"(*) ^:-", &[], 10)
                .expect("search")
                .is_empty()
        );
        assert!(index.search("", &[], 10).expect("search").is_empty());
    }

    #[test]
    fn list_filters_sorts_and_pages() {
        let index = sample_index();
        let papers = index
            .list(&ListQuery {
                object_type: Some(ObjectType::PAPER),
                sort: SortKey::Year,
                descending: true,
                limit: 1,
                ..ListQuery::default()
            })
            .expect("list");
        assert_eq!(papers.total, 2);
        assert_eq!(papers.items.len(), 1);
        assert_eq!(papers.items[0].id, "p1");
        assert_eq!(papers.items[0].fields["year"], FieldValue::Integer(2024));
        assert!(!papers.items[0].fields.contains_key("abstract"));

        let tagged = index
            .list(&ListQuery {
                tag: Some("#DIVERSITY".into()),
                ..ListQuery::default()
            })
            .expect("list");
        assert_eq!(tagged.total, 2);

        for direction in ["ai homogenization", "d1"] {
            let in_direction = index
                .list(&ListQuery {
                    direction: Some(direction.into()),
                    ..ListQuery::default()
                })
                .expect("list");
            assert_eq!(in_direction.total, 1);
            assert_eq!(in_direction.items[0].id, "p1");
        }

        let supporting = index
            .list(&ListQuery {
                stance: Some("supports".into()),
                ..ListQuery::default()
            })
            .expect("list");
        assert_eq!(supporting.total, 1);
    }

    #[test]
    fn backlinks_cover_links_aliases_relations_and_directions() {
        let index = sample_index();
        let concept = index.backlinks("c1").expect("backlinks");
        assert_eq!(concept.len(), 1);
        assert_eq!(concept[0].id, "p1");
        assert_eq!(concept[0].kind, "link");

        let idea = index.backlinks("i1").expect("backlinks");
        assert_eq!(idea.len(), 1);
        assert_eq!(idea[0].kind, "supports");

        let direction = index.backlinks("d1").expect("backlinks");
        assert_eq!(direction.len(), 1);
        assert_eq!(direction[0].kind, "direction");
    }

    #[test]
    fn outgoing_links_report_resolved_and_unresolved_targets() {
        let index = sample_index();
        let links = index.outgoing_links("p1").expect("links");
        assert_eq!(links.len(), 3);
        assert_eq!(
            links[0].resolved.as_ref().map(|r| r.id.as_str()),
            Some("c1")
        );
        assert_eq!(
            links[1].resolved.as_ref().map(|r| r.id.as_str()),
            Some("c1")
        );
        assert_eq!(links[2].target, "Unknown Thing");
        assert!(links[2].resolved.is_none());
    }

    #[test]
    fn file_name_wins_over_title_when_names_clash() {
        let index = sample_index();
        let impostor = document("c2", ObjectType::CONCEPT, "Mode Collapse", "");
        index
            .upsert_object(
                "Concepts/Mode Collapse 2.md",
                "rev",
                FileStamp::default(),
                &impostor,
                crate::space::research_description().fields_of(&ObjectType::CONCEPT),
            )
            .expect("upsert");
        let resolved = index.resolve_name("mode collapse").expect("resolve");
        assert_eq!(resolved.map(|found| found.id), Some("c1".to_owned()));
        assert_eq!(index.backlinks("c2").expect("backlinks"), Vec::new());
    }

    #[test]
    fn upsert_replaces_previous_state_of_the_same_object() {
        let index = sample_index();
        let renamed = document("c1", ObjectType::CONCEPT, "Diversity Collapse", "New text");
        index
            .upsert_object(
                "Concepts/Diversity Collapse.md",
                "rev2",
                FileStamp::default(),
                &renamed,
                crate::space::research_description().fields_of(&ObjectType::CONCEPT),
            )
            .expect("upsert");
        assert!(
            index
                .locate_at("Concepts/Mode Collapse.md")
                .expect("locate")
                .is_none()
        );
        let located = index.locate("c1").expect("locate").expect("exists");
        assert_eq!(located.path, "Concepts/Diversity Collapse.md");
        assert_eq!(located.revision, "rev2");
        assert!(
            index
                .search("diversity generated", &[], 10)
                .expect("search")
                .is_empty()
        );
        assert_eq!(index.tags().expect("tags").len(), 2);
        assert_eq!(index.counts().expect("counts").concepts, 1);
    }

    #[test]
    fn removal_cleans_every_table() {
        let index = sample_index();
        let removed = index
            .remove_object_at("papers/homogenization in llm outputs.md")
            .expect("remove");
        assert_eq!(removed.as_deref(), Some("p1"));
        assert!(index.backlinks("c1").expect("backlinks").is_empty());
        let remaining = index.search("homogeniz", &[], 10).expect("search");
        assert!(remaining.iter().all(|hit| hit.id != "p1"));
        assert_eq!(index.counts().expect("counts").papers, 1);
        assert_eq!(
            index.remove_object_at("Papers/missing.md").expect("remove"),
            None
        );
    }

    #[test]
    fn tags_are_counted_case_insensitively() {
        let index = sample_index();
        let tags = index.tags().expect("tags");
        assert_eq!(tags[0].count, 2);
        assert_eq!(normalize_key(&tags[0].tag), "diversity");
        assert_eq!(tags[1].tag, "llm");
    }

    #[test]
    fn suggestions_prefer_prefix_matches_and_aliases() {
        let index = sample_index();
        let by_prefix = index.suggest("mo", 5).expect("suggest");
        assert_eq!(by_prefix[0].id, "c1");
        assert_eq!(by_prefix[0].link_target, "Mode Collapse");
        let by_alias = index.suggest("collapse", 5).expect("suggest");
        assert_eq!(by_alias[0].id, "c1");
        let by_middle = index.suggest("hypo", 5).expect("suggest");
        assert_eq!(by_middle[0].id, "i1");
        assert_eq!(index.suggest("100%", 5).expect("suggest"), Vec::new());
        assert_eq!(index.suggest("", 3).expect("suggest").len(), 3);
    }

    #[test]
    fn boards_track_the_objects_they_show() {
        let index = sample_index();
        let items = [
            BoardItemRecord {
                object_id: Some("i1".into()),
                file_path: Some("Ideas/Main hypothesis.md".into()),
            },
            BoardItemRecord {
                object_id: None,
                file_path: Some("Concepts/Mode Collapse.md".into()),
            },
        ];
        index
            .upsert_board(
                "Boards/Hypothesis.canvas",
                "rev",
                FileStamp::default(),
                &items,
            )
            .expect("upsert board");
        assert_eq!(index.boards().expect("boards")[0].item_count, 2);
        let by_id = index.boards_containing("i1", "elsewhere").expect("boards");
        assert_eq!(by_id[0].name, "Hypothesis");
        let by_path = index
            .boards_containing("c1", "Concepts/Mode Collapse.md")
            .expect("boards");
        assert_eq!(by_path.len(), 1);
        assert!(
            index
                .is_path_taken("boards/hypothesis.CANVAS")
                .expect("taken")
        );
        assert!(
            index
                .remove_board_at("Boards/Hypothesis.canvas")
                .expect("remove")
        );
        assert!(
            index
                .boards_containing("i1", "x")
                .expect("boards")
                .is_empty()
        );
        assert_eq!(index.counts().expect("counts").boards, 0);
    }

    #[test]
    fn graph_connects_links_relations_and_directions() {
        let index = sample_index();
        let graph = index.graph(0).expect("graph");
        assert_eq!(graph.total_nodes, 5);
        assert_eq!(graph.nodes.len(), 5);
        let edge = |source: &str, target: &str, kind: &str| GraphEdge {
            source: source.into(),
            target: target.into(),
            kind: kind.into(),
        };
        assert!(graph.edges.contains(&edge("p1", "c1", "link")));
        assert!(graph.edges.contains(&edge("p1", "i1", "supports")));
        assert!(graph.edges.contains(&edge("p1", "d1", "direction")));
        assert_eq!(graph.edges.len(), 3);
        let degree_of = |id: &str| {
            graph
                .nodes
                .iter()
                .find(|node| node.id == id)
                .map(|node| node.degree)
        };
        assert_eq!(degree_of("p1"), Some(3));
        assert_eq!(degree_of("p2"), Some(0));

        let limited = index.graph(2).expect("graph");
        assert_eq!(limited.total_nodes, 5);
        assert_eq!(limited.nodes.len(), 2);
        assert_eq!(limited.nodes[0].id, "p1");
        assert!(limited.edges.len() <= 1);
    }

    #[test]
    fn known_files_list_objects_and_boards() {
        let index = sample_index();
        index
            .upsert_board("Boards/P.canvas", "rev", FileStamp::default(), &[])
            .expect("upsert board");
        let known = index.known_files().expect("known");
        assert_eq!(known.len(), 6);
        assert!(known.iter().any(|file| file.object_id.is_none()));
    }

    #[test]
    fn arxiv_lookup_finds_existing_paper() {
        let index = sample_index();
        let mut paper = document("p3", ObjectType::PAPER, "With arxiv", "");
        paper
            .fields
            .insert("arxiv_id".into(), FieldValue::Text("2301.12345".into()));
        insert(&index, &paper);
        assert_eq!(
            index.find_by_arxiv_id("2301.12345").expect("find"),
            Some("p3".to_owned())
        );
        assert_eq!(index.find_by_arxiv_id("0000.00000").expect("find"), None);
    }
}
