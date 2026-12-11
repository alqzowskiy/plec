use std::fs;
use std::io;
use std::path::PathBuf;
use std::sync::Arc;

use crate::error::{PlecError, PlecResult};
use crate::index::TypeCount;
use crate::model::ObjectType;
use crate::schema::{FieldDefinition, FieldKind, RESERVED_FIELD_NAMES};
use crate::seed::Language;
use crate::space::{
    DescriptionSource, ProjectSettings, SPACE_FILE, SpaceDescription, SpacePreset, SpaceState,
    TypeColor, TypeDefinition, TypeView, project_root_for,
};
use crate::vault::{VaultFileKind, VaultPaths, file_stem_for_title, revision_of, write_atomic};

use super::Workspace;
use super::sync::Inner;
use super::synced::SyncActor;
use super::views::VaultChange;
use crate::activity::ActivityAction;

const LONGEST_GENERATED_IDENTIFIER: usize = 40;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SpaceSetup {
    pub seeds_starter_data: bool,
    pub project_root: Option<PathBuf>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FieldDraft {
    pub label: String,
    pub kind: FieldKind,
    pub choices: Vec<String>,
    pub default_choice: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FieldPatch {
    pub label: Option<String>,
    pub choices: Option<Vec<String>>,
    pub default_choice: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TypeDraft {
    pub name: String,
    pub singular: String,
    pub icon: Option<String>,
    pub color: Option<TypeColor>,
    pub view: Option<TypeView>,
    pub fields: Vec<FieldDraft>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TypePatch {
    pub name: Option<String>,
    pub singular: Option<String>,
    pub icon: Option<String>,
    pub color: Option<TypeColor>,
    pub view: Option<TypeView>,
    pub group_by: Option<String>,
    pub hidden: Option<bool>,
}

fn transliterated(character: char) -> Option<&'static str> {
    let table: &[(char, &str)] = &[
        ('а', "a"),
        ('б', "b"),
        ('в', "v"),
        ('г', "g"),
        ('д', "d"),
        ('е', "e"),
        ('ё', "e"),
        ('ж', "zh"),
        ('з', "z"),
        ('и', "i"),
        ('й', "i"),
        ('к', "k"),
        ('л', "l"),
        ('м', "m"),
        ('н', "n"),
        ('о', "o"),
        ('п', "p"),
        ('р', "r"),
        ('с', "s"),
        ('т', "t"),
        ('у', "u"),
        ('ф', "f"),
        ('х', "kh"),
        ('ц', "ts"),
        ('ч', "ch"),
        ('ш', "sh"),
        ('щ', "shch"),
        ('ъ', ""),
        ('ы', "y"),
        ('ь', ""),
        ('э', "e"),
        ('ю', "yu"),
        ('я', "ya"),
    ];
    table
        .iter()
        .find(|(letter, _)| *letter == character)
        .map(|(_, latin)| *latin)
}

pub fn identifier_from(text: &str, fallback: &str) -> String {
    let mut slug = String::new();
    for character in text.trim().to_lowercase().chars() {
        if character.is_ascii_lowercase() || character.is_ascii_digit() {
            slug.push(character);
        } else if let Some(latin) = transliterated(character) {
            slug.push_str(latin);
        } else if !slug.ends_with('_') {
            slug.push('_');
        }
    }
    let trimmed: String = slug
        .trim_matches('_')
        .chars()
        .take(LONGEST_GENERATED_IDENTIFIER)
        .collect();
    let trimmed = trimmed.trim_end_matches('_');
    if trimmed
        .chars()
        .next()
        .is_some_and(|first| first.is_ascii_lowercase())
    {
        trimmed.to_owned()
    } else if trimmed.is_empty() {
        fallback.to_owned()
    } else {
        format!("{fallback}_{trimmed}")
    }
}

fn unique(candidate: String, taken: impl Fn(&str) -> bool) -> String {
    if !taken(&candidate) {
        return candidate;
    }
    (2u32..)
        .map(|suffix| format!("{candidate}_{suffix}"))
        .find(|option| !taken(option))
        .unwrap_or(candidate)
}

fn clean_text(text: &str) -> Option<String> {
    let cleaned = text.split_whitespace().collect::<Vec<_>>().join(" ");
    (!cleaned.is_empty()).then_some(cleaned)
}

fn field_from_draft(draft: &FieldDraft, taken: &[String]) -> PlecResult<FieldDefinition> {
    let label =
        clean_text(&draft.label).ok_or_else(|| PlecError::invalid("a field needs a label"))?;
    let name = unique(identifier_from(&label, "field"), |candidate| {
        taken.iter().any(|known| known == candidate) || RESERVED_FIELD_NAMES.contains(&candidate)
    });
    let mut field = FieldDefinition::new(&name, draft.kind);
    field.label = Some(label);
    if draft.kind == FieldKind::Choice {
        field.choices = clean_choices(&draft.choices);
        field.default_choice = draft
            .default_choice
            .as_deref()
            .and_then(clean_text)
            .map(|choice| choice.to_lowercase());
    }
    Ok(field)
}

fn clean_choices(choices: &[String]) -> Vec<String> {
    let mut cleaned: Vec<String> = Vec::new();
    for choice in choices {
        if let Some(choice) = clean_text(choice).map(|choice| choice.to_lowercase())
            && !cleaned.contains(&choice)
        {
            cleaned.push(choice);
        }
    }
    cleaned
}

pub(crate) fn load_space_state(paths: &VaultPaths) -> SpaceState {
    let bytes = match fs::read(paths.space_file()) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let _ = fs::remove_file(paths.space_cache_file());
            return SpaceState::research();
        }
        Err(error) => {
            return from_cache(
                paths,
                None,
                vec![format!("space.yaml cannot be read: {error}")],
            );
        }
    };
    let revision = Some(revision_of(&bytes));
    let Ok(text) = String::from_utf8(bytes) else {
        return from_cache(
            paths,
            revision,
            vec!["space.yaml is not UTF-8 text".to_owned()],
        );
    };
    match SpaceDescription::parse(&text) {
        Ok(description) => {
            let cache = paths.space_cache_file();
            if fs::read_to_string(&cache).ok().as_deref() != Some(text.as_str()) {
                let _ = write_atomic(&cache, text.as_bytes());
            }
            SpaceState {
                description: Arc::new(description),
                source: DescriptionSource::File,
                problems: Vec::new(),
                revision,
            }
        }
        Err(problems) => from_cache(paths, revision, problems),
    }
}

fn from_cache(paths: &VaultPaths, revision: Option<String>, problems: Vec<String>) -> SpaceState {
    let cached = fs::read_to_string(paths.space_cache_file())
        .ok()
        .and_then(|text| SpaceDescription::parse(&text).ok());
    match cached {
        Some(description) => SpaceState {
            description: Arc::new(description),
            source: DescriptionSource::Cache,
            problems,
            revision,
        },
        None => SpaceState {
            description: Arc::new(SpaceDescription::research()),
            source: DescriptionSource::Fallback,
            problems,
            revision,
        },
    }
}

impl Inner {
    pub fn reload_space(&mut self, changes: &mut Vec<VaultChange>) -> PlecResult<()> {
        let state = load_space_state(&self.paths);
        if state == self.space {
            return Ok(());
        }
        let rebuild = !state.description.indexes_like(&self.space.description);
        self.space = state;
        changes.push(VaultChange::SpaceChanged);
        if rebuild {
            self.paths.ensure_layout(&self.space.description)?;
            self.index.clear()?;
            self.known.clear();
            let mut rebuilt = Vec::new();
            self.reconcile(None, &mut rebuilt)?;
            changes.push(VaultChange::IndexRebuilt);
        }
        Ok(())
    }

    fn require_valid_file(&self) -> PlecResult<()> {
        match self.space.source {
            DescriptionSource::Builtin | DescriptionSource::File => Ok(()),
            DescriptionSource::Cache | DescriptionSource::Fallback => {
                Err(PlecError::invalid(format!(
                    "space.yaml has a problem, fix it before changing tabs: {}",
                    self.space.problems.join("; ")
                )))
            }
        }
    }

    fn write_space(
        &mut self,
        mut description: SpaceDescription,
        expected_revision: Option<&str>,
        changes: &mut Vec<VaultChange>,
    ) -> PlecResult<SpaceState> {
        let file = self.paths.space_file();
        let current_revision = match fs::read(&file) {
            Ok(bytes) => Some(revision_of(&bytes)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => None,
            Err(error) => return Err(error.into()),
        };
        let expected = expected_revision
            .map(str::trim)
            .filter(|revision| !revision.is_empty());
        if current_revision.as_deref() != expected {
            return Err(PlecError::RevisionConflict {
                current_revision: current_revision.unwrap_or_default(),
            });
        }
        description.carry_extras_from(&self.space.description);
        let text = description.render();
        SpaceDescription::parse(&text)
            .map_err(|problems| PlecError::invalid(problems.join("; ")))?;
        write_atomic(&file, text.as_bytes())?;
        self.reload_space(changes)?;
        Ok(self.space.clone())
    }

    fn edit_space(
        &mut self,
        changes: &mut Vec<VaultChange>,
        edit: impl FnOnce(&mut SpaceDescription, &Inner) -> PlecResult<()>,
    ) -> PlecResult<SpaceState> {
        self.require_valid_file()?;
        let revision = self.space.revision.clone();
        let mut description = (*self.space.description).clone();
        edit(&mut description, self)?;
        self.write_space(description, revision.as_deref(), changes)
    }

    fn objects_of_type(&self, object_type: &ObjectType) -> PlecResult<u64> {
        Ok(self
            .index
            .type_counts()?
            .into_iter()
            .find(|count| count.object_type == *object_type)
            .map_or(0, |count| count.count))
    }
}

fn definition_mut<'a>(
    description: &'a mut SpaceDescription,
    id: &ObjectType,
) -> PlecResult<&'a mut TypeDefinition> {
    description
        .types
        .iter_mut()
        .find(|definition| definition.id == *id)
        .ok_or_else(|| PlecError::not_found(format!("type '{id}'")))
}

fn folder_is_taken(description: &SpaceDescription, folder: &str) -> bool {
    description.type_for_folder(folder).is_some()
        || folder.eq_ignore_ascii_case(crate::vault::BOARDS_FOLDER)
        || folder.eq_ignore_ascii_case(crate::vault::ATTACHMENTS_FOLDER)
        || crate::model::BuiltinKind::ALL
            .iter()
            .any(|kind| folder.eq_ignore_ascii_case(kind.folder()))
}

impl Workspace {
    pub fn create_space(
        root: impl Into<PathBuf>,
        preset: SpacePreset,
        language: Language,
        setup: &SpaceSetup,
    ) -> PlecResult<Arc<Self>> {
        let root = root.into();
        if preset == SpacePreset::Research {
            return Self::open_with_starter_data(root, language, setup.seeds_starter_data);
        }
        let file = root.join(SPACE_FILE);
        if file.exists() {
            return Err(PlecError::invalid(
                "this folder already has a space.yaml, open it instead",
            ));
        }
        let mut description = SpaceDescription::preset(preset, language);
        if let Some(project_root) = &setup.project_root {
            fs::create_dir_all(&root)?;
            let stored = project_root_for(&root, project_root);
            description.project = Some(ProjectSettings {
                root: Some(stored),
                ..ProjectSettings::default()
            });
        }
        write_atomic(&file, description.render().as_bytes())?;
        Self::open_with_starter_data(root, language, false)
    }

    pub fn space(&self) -> SpaceState {
        super::lock(&self.inner).space.clone()
    }

    pub fn space_description(&self) -> Arc<SpaceDescription> {
        self.space().description
    }

    pub fn classify_path(&self, relative: &str) -> Option<VaultFileKind> {
        self.space_description().classify(relative)
    }

    pub fn type_definitions(&self) -> Vec<TypeDefinition> {
        self.space_description().types.clone()
    }

    pub fn type_definition(&self, id: &ObjectType) -> Option<TypeDefinition> {
        self.space_description().type_definition(id).cloned()
    }

    pub fn resolve_type(&self, text: &str) -> PlecResult<ObjectType> {
        let description = self.space_description();
        description.resolve_type(text).ok_or_else(|| {
            let known: Vec<String> = description
                .types
                .iter()
                .map(|definition| definition.id.to_string())
                .collect();
            PlecError::invalid(format!(
                "unknown type '{}', this space has: {}",
                text.trim(),
                known.join(", ")
            ))
        })
    }

    pub fn type_counts(&self) -> PlecResult<Vec<TypeCount>> {
        self.read(|inner| {
            let counted = inner.index.type_counts()?;
            Ok(inner
                .description()
                .types
                .iter()
                .map(|definition| TypeCount {
                    object_type: definition.id.clone(),
                    count: counted
                        .iter()
                        .find(|count| count.object_type == definition.id)
                        .map_or(0, |count| count.count),
                })
                .collect())
        })
    }

    pub fn reload_space(&self) -> PlecResult<SpaceState> {
        self.mutate(|inner, changes| {
            inner.reload_space(changes)?;
            Ok(inner.space.clone())
        })
    }

    pub fn replace_space(
        &self,
        description: SpaceDescription,
        expected_revision: Option<&str>,
    ) -> PlecResult<SpaceState> {
        self.mutate(|inner, changes| inner.write_space(description, expected_revision, changes))
    }

    pub fn add_type(&self, draft: TypeDraft) -> PlecResult<TypeDefinition> {
        let mut created: Option<ObjectType> = None;
        let state = self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let name = clean_text(&draft.name)
                    .ok_or_else(|| PlecError::invalid("a tab needs a name"))?;
                let singular = clean_text(&draft.singular).unwrap_or_else(|| name.clone());
                let id_text = unique(identifier_from(&singular, "type"), |candidate| {
                    ObjectType::parse(candidate)
                        .is_some_and(|candidate| description.has_type(&candidate))
                        || crate::model::BuiltinKind::parse(candidate).is_some()
                });
                let id = ObjectType::new(&id_text)?;
                let base_folder = file_stem_for_title(&name);
                let folder = if folder_is_taken(description, &base_folder) {
                    (2u32..)
                        .map(|suffix| format!("{base_folder} {suffix}"))
                        .find(|candidate| !folder_is_taken(description, candidate))
                        .unwrap_or(base_folder)
                } else {
                    base_folder
                };
                let mut definition = TypeDefinition::custom(id.clone(), &name, &singular, &folder);
                if let Some(icon) = draft.icon.as_deref().and_then(clean_text) {
                    definition.icon = icon;
                }
                if let Some(color) = draft.color {
                    definition.color = color;
                }
                if let Some(view) = draft.view {
                    definition.view = view;
                }
                for field in &draft.fields {
                    let taken: Vec<String> = definition
                        .fields
                        .iter()
                        .map(|field| field.name.clone())
                        .collect();
                    definition.fields.push(field_from_draft(field, &taken)?);
                }
                description.types.push(definition);
                created = Some(id);
                Ok(())
            })
        })?;
        let id = created.ok_or_else(|| PlecError::invalid("the tab was not added"))?;
        state
            .description
            .type_definition(&id)
            .cloned()
            .ok_or_else(|| PlecError::not_found(format!("type '{id}'")))
    }

    pub fn update_type(&self, id: &ObjectType, patch: TypePatch) -> PlecResult<TypeDefinition> {
        let state = self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let definition = definition_mut(description, id)?;
                let builtin = definition.builtin.is_some();
                if let Some(name) = &patch.name {
                    match (clean_text(name), builtin) {
                        (Some(name), _) => definition.name = Some(name),
                        (None, true) => definition.name = None,
                        (None, false) => return Err(PlecError::invalid("a tab needs a name")),
                    }
                }
                if let Some(singular) = &patch.singular {
                    match (clean_text(singular), builtin) {
                        (Some(singular), _) => definition.singular = Some(singular),
                        (None, true) => definition.singular = None,
                        (None, false) => {
                            return Err(PlecError::invalid("a tab needs a singular name"));
                        }
                    }
                }
                if let Some(icon) = &patch.icon {
                    definition.icon =
                        clean_text(icon).unwrap_or_else(|| definition.default_icon().to_owned());
                }
                if let Some(color) = patch.color {
                    definition.color = color;
                }
                if let Some(view) = patch.view {
                    definition.view = view;
                }
                if let Some(group_by) = &patch.group_by {
                    definition.group_by = clean_text(group_by);
                }
                if let Some(hidden) = patch.hidden {
                    definition.hidden = hidden;
                }
                Ok(())
            })
        })?;
        state
            .description
            .type_definition(id)
            .cloned()
            .ok_or_else(|| PlecError::not_found(format!("type '{id}'")))
    }

    pub fn move_type(&self, id: &ObjectType, position: u32) -> PlecResult<SpaceState> {
        self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let from = description
                    .types
                    .iter()
                    .position(|definition| definition.id == *id)
                    .ok_or_else(|| PlecError::not_found(format!("type '{id}'")))?;
                let definition = description.types.remove(from);
                let to = (position as usize).min(description.types.len());
                description.types.insert(to, definition);
                Ok(())
            })
        })
    }

    pub fn remove_type(&self, id: &ObjectType) -> PlecResult<SpaceState> {
        self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, inner| {
                let definition = description
                    .type_definition(id)
                    .ok_or_else(|| PlecError::not_found(format!("type '{id}'")))?;
                if definition.builtin.is_some() {
                    return Err(PlecError::invalid(format!(
                        "'{id}' is built in, hide it instead of removing it"
                    )));
                }
                let count = inner.objects_of_type(id)?;
                if count > 0 {
                    return Err(PlecError::invalid(format!(
                        "'{id}' still has {count} objects, move or trash them first"
                    )));
                }
                if description.types.len() == 1 {
                    return Err(PlecError::invalid("a space needs at least one tab"));
                }
                description.types.retain(|definition| definition.id != *id);
                Ok(())
            })
        })
    }

    pub fn add_field(&self, id: &ObjectType, draft: FieldDraft) -> PlecResult<FieldDefinition> {
        let mut created = String::new();
        let state = self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let definition = definition_mut(description, id)?;
                let taken: Vec<String> = definition
                    .fields
                    .iter()
                    .map(|field| field.name.clone())
                    .collect();
                let field = field_from_draft(&draft, &taken)?;
                created = field.name.clone();
                definition.fields.push(field);
                Ok(())
            })
        })?;
        state
            .description
            .type_definition(id)
            .and_then(|definition| definition.field(&created))
            .cloned()
            .ok_or_else(|| PlecError::not_found(format!("field '{created}'")))
    }

    pub fn update_field(
        &self,
        id: &ObjectType,
        name: &str,
        patch: FieldPatch,
    ) -> PlecResult<FieldDefinition> {
        let state = self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let definition = definition_mut(description, id)?;
                let field = definition
                    .fields
                    .iter_mut()
                    .find(|field| field.name == name)
                    .ok_or_else(|| PlecError::not_found(format!("field '{name}' of '{id}'")))?;
                if field.builtin {
                    return Err(PlecError::invalid(format!(
                        "the field '{name}' is built in and cannot be changed"
                    )));
                }
                if let Some(label) = &patch.label {
                    field.label = clean_text(label);
                }
                if field.kind == FieldKind::Choice {
                    if let Some(choices) = &patch.choices {
                        field.choices = clean_choices(choices);
                        if field
                            .default_choice
                            .as_ref()
                            .is_some_and(|choice| !field.choices.contains(choice))
                        {
                            field.default_choice = None;
                        }
                    }
                    if let Some(default) = &patch.default_choice {
                        field.default_choice = clean_text(default).map(|text| text.to_lowercase());
                    }
                }
                Ok(())
            })
        })?;
        state
            .description
            .type_definition(id)
            .and_then(|definition| definition.field(name))
            .cloned()
            .ok_or_else(|| PlecError::not_found(format!("field '{name}'")))
    }

    pub fn remove_field(&self, id: &ObjectType, name: &str) -> PlecResult<SpaceState> {
        self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let definition = definition_mut(description, id)?;
                let field = definition
                    .field(name)
                    .ok_or_else(|| PlecError::not_found(format!("field '{name}' of '{id}'")))?;
                if field.builtin {
                    return Err(PlecError::invalid(format!(
                        "the field '{name}' is built in and cannot be removed"
                    )));
                }
                definition.fields.retain(|field| field.name != name);
                if definition.group_by.as_deref() == Some(name) {
                    definition.group_by = None;
                }
                Ok(())
            })
        })
    }

    pub fn set_project_root(&self, project_root: Option<&str>) -> PlecResult<SpaceState> {
        let space_root = self.root().to_path_buf();
        self.mutate(|inner, changes| {
            inner.edit_space(changes, |description, _| {
                let stored = project_root
                    .map(str::trim)
                    .filter(|path| !path.is_empty())
                    .map(|path| project_root_for(&space_root, std::path::Path::new(path)));
                let mut project = description.project.clone().unwrap_or_default();
                project.root = stored;
                description.project = Some(project);
                Ok(())
            })
        })
    }

    pub fn space_file_text(&self) -> PlecResult<Option<String>> {
        match fs::read_to_string(self.absolute_path(SPACE_FILE)) {
            Ok(text) => Ok(Some(text)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error.into()),
        }
    }

    pub fn write_synced_space_file(&self, text: Option<&str>, actor: &SyncActor) -> PlecResult<()> {
        if self.space_file_text()?.as_deref() == text {
            return Ok(());
        }
        self.mutate_by(ActivityAction::Updated, actor, |inner, changes| {
            let file = inner.paths.space_file();
            match text {
                Some(text) => write_atomic(&file, text.as_bytes())?,
                None => match fs::remove_file(&file) {
                    Ok(()) => {}
                    Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                    Err(error) => return Err(error.into()),
                },
            }
            inner.reload_space(changes)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::is_identifier;

    #[test]
    fn identifiers_are_made_from_names_in_both_languages() {
        assert_eq!(identifier_from("Reading list", "type"), "reading_list");
        assert_eq!(identifier_from("Задача", "type"), "zadacha");
        assert_eq!(identifier_from("  Due date!  ", "field"), "due_date");
        assert_eq!(identifier_from("2024 goals", "field"), "field_2024_goals");
        assert_eq!(identifier_from("???", "field"), "field");
        assert!(is_identifier(&identifier_from(
            &"Очень длинное название ".repeat(9),
            "type"
        )));
        assert_eq!(
            unique("task".to_owned(), |candidate| ["task", "task_2"]
                .contains(&candidate)),
            "task_3"
        );
    }
}
