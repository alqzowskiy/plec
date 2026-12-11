use std::fs;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, OnceLock};

use serde::{Deserialize, Serialize};
use serde_yaml::{Mapping, Value};

use crate::model::{BuiltinKind, FieldMap, ObjectType, is_identifier};
use crate::schema::{
    FieldDefinition, FieldKind, RESERVED_FIELD_NAMES, builtin_field_definitions, conform_value,
};
use crate::seed::Language;
use crate::vault::{
    ATTACHMENTS_FOLDER, BOARD_EXTENSION, BOARDS_FOLDER, OBJECT_EXTENSION, VaultFileKind,
    file_stem_for_title,
};

pub const SPACE_FILE: &str = "space.yaml";
pub const SPACE_CACHE_FILE: &str = "space.cache.yaml";
pub const SPACE_VERSION: u32 = 1;
pub const DEFAULT_ICON: &str = "doc.text";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpacePreset {
    Research,
    Project,
    Blank,
}

impl SpacePreset {
    pub const ALL: [SpacePreset; 3] = [
        SpacePreset::Research,
        SpacePreset::Project,
        SpacePreset::Blank,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            SpacePreset::Research => "research",
            SpacePreset::Project => "project",
            SpacePreset::Blank => "blank",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL
            .into_iter()
            .find(|preset| preset.as_str() == wanted)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TypeView {
    #[default]
    List,
    Table,
    Kanban,
}

impl TypeView {
    pub const ALL: [TypeView; 3] = [TypeView::List, TypeView::Table, TypeView::Kanban];

    pub fn as_str(self) -> &'static str {
        match self {
            TypeView::List => "list",
            TypeView::Table => "table",
            TypeView::Kanban => "kanban",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        Self::ALL.into_iter().find(|view| view.as_str() == wanted)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TypeColor {
    Blue,
    Green,
    Orange,
    Purple,
    Pink,
    Red,
    Yellow,
    Teal,
    Gray,
    Brown,
}

impl TypeColor {
    pub const ALL: [TypeColor; 10] = [
        TypeColor::Blue,
        TypeColor::Green,
        TypeColor::Orange,
        TypeColor::Purple,
        TypeColor::Pink,
        TypeColor::Red,
        TypeColor::Yellow,
        TypeColor::Teal,
        TypeColor::Gray,
        TypeColor::Brown,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            TypeColor::Blue => "blue",
            TypeColor::Green => "green",
            TypeColor::Orange => "orange",
            TypeColor::Purple => "purple",
            TypeColor::Pink => "pink",
            TypeColor::Red => "red",
            TypeColor::Yellow => "yellow",
            TypeColor::Teal => "teal",
            TypeColor::Gray => "gray",
            TypeColor::Brown => "brown",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        let wanted = text.trim().to_lowercase();
        if wanted == "grey" {
            return Some(TypeColor::Gray);
        }
        Self::ALL.into_iter().find(|color| color.as_str() == wanted)
    }
}

pub fn builtin_icon(kind: BuiltinKind) -> &'static str {
    match kind {
        BuiltinKind::Paper => "doc.text",
        BuiltinKind::Concept => "book.closed",
        BuiltinKind::Idea => "lightbulb",
        BuiltinKind::Direction => "signpost.right",
    }
}

pub fn builtin_color(kind: BuiltinKind) -> TypeColor {
    match kind {
        BuiltinKind::Paper => TypeColor::Blue,
        BuiltinKind::Concept => TypeColor::Green,
        BuiltinKind::Idea => TypeColor::Orange,
        BuiltinKind::Direction => TypeColor::Purple,
    }
}

pub fn builtin_names(kind: BuiltinKind, language: Language) -> (&'static str, &'static str) {
    match (kind, language) {
        (BuiltinKind::Paper, Language::English) => ("Papers", "Paper"),
        (BuiltinKind::Concept, Language::English) => ("Concepts", "Concept"),
        (BuiltinKind::Idea, Language::English) => ("Ideas", "Idea"),
        (BuiltinKind::Direction, Language::English) => ("Directions", "Direction"),
        (BuiltinKind::Paper, Language::Russian) => ("Статьи", "Статья"),
        (BuiltinKind::Concept, Language::Russian) => ("Понятия", "Понятие"),
        (BuiltinKind::Idea, Language::Russian) => ("Идеи", "Идея"),
        (BuiltinKind::Direction, Language::Russian) => ("Направления", "Направление"),
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TypeDefinition {
    pub id: ObjectType,
    pub builtin: Option<BuiltinKind>,
    pub name: Option<String>,
    pub singular: Option<String>,
    pub folder: String,
    pub icon: String,
    pub color: TypeColor,
    pub view: TypeView,
    pub group_by: Option<String>,
    pub hidden: bool,
    pub fields: Vec<FieldDefinition>,
    pub extra: Mapping,
}

impl TypeDefinition {
    pub fn builtin(kind: BuiltinKind) -> Self {
        Self {
            id: kind.object_type(),
            builtin: Some(kind),
            name: None,
            singular: None,
            folder: kind.folder().to_owned(),
            icon: builtin_icon(kind).to_owned(),
            color: builtin_color(kind),
            view: TypeView::List,
            group_by: None,
            hidden: false,
            fields: builtin_field_definitions(kind),
            extra: Mapping::new(),
        }
    }

    pub fn custom(id: ObjectType, name: &str, singular: &str, folder: &str) -> Self {
        Self {
            id,
            builtin: None,
            name: Some(name.to_owned()),
            singular: Some(singular.to_owned()),
            folder: folder.to_owned(),
            icon: DEFAULT_ICON.to_owned(),
            color: TypeColor::Gray,
            view: TypeView::List,
            group_by: None,
            hidden: false,
            fields: Vec::new(),
            extra: Mapping::new(),
        }
    }

    pub fn default_icon(&self) -> &'static str {
        self.builtin.map_or(DEFAULT_ICON, builtin_icon)
    }

    pub fn default_color(&self) -> TypeColor {
        self.builtin.map_or(TypeColor::Gray, builtin_color)
    }

    pub fn display_name(&self, language: Language) -> String {
        match (&self.name, self.builtin) {
            (Some(name), _) => name.clone(),
            (None, Some(kind)) => builtin_names(kind, language).0.to_owned(),
            (None, None) => self.id.to_string(),
        }
    }

    pub fn display_singular(&self, language: Language) -> String {
        match (&self.singular, self.builtin) {
            (Some(singular), _) => singular.clone(),
            (None, Some(kind)) => builtin_names(kind, language).1.to_owned(),
            (None, None) => self.id.to_string(),
        }
    }

    pub fn field(&self, name: &str) -> Option<&FieldDefinition> {
        self.fields.iter().find(|field| field.name == name)
    }

    pub fn kanban_field(&self) -> Option<&FieldDefinition> {
        match &self.group_by {
            Some(name) => self
                .field(name)
                .filter(|field| field.kind == FieldKind::Choice),
            None => self
                .fields
                .iter()
                .find(|field| field.kind == FieldKind::Choice),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ProjectSettings {
    pub root: Option<String>,
    pub extra: Mapping,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpaceDescription {
    pub version: u32,
    pub preset: Option<String>,
    pub types: Vec<TypeDefinition>,
    pub project: Option<ProjectSettings>,
    pub extra: Mapping,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DescriptionSource {
    Builtin,
    File,
    Cache,
    Fallback,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SpaceState {
    pub description: Arc<SpaceDescription>,
    pub source: DescriptionSource,
    pub problems: Vec<String>,
    pub revision: Option<String>,
}

impl SpaceState {
    pub fn research() -> Self {
        Self {
            description: Arc::new(SpaceDescription::research()),
            source: DescriptionSource::Builtin,
            problems: Vec::new(),
            revision: None,
        }
    }
}

pub fn project_root_for(space_root: &Path, project_root: &Path) -> String {
    if project_root.is_relative() {
        return project_root.to_string_lossy().replace('\\', "/");
    }
    let space = fs::canonicalize(space_root).unwrap_or_else(|_| space_root.to_path_buf());
    let project = fs::canonicalize(project_root).unwrap_or_else(|_| project_root.to_path_buf());
    let space_parts: Vec<Component> = space.components().collect();
    let project_parts: Vec<Component> = project.components().collect();
    let common = space_parts
        .iter()
        .zip(&project_parts)
        .take_while(|(first, second)| first == second)
        .count();
    if common <= 1 {
        return project.display().to_string();
    }
    let mut parts: Vec<String> = vec!["..".to_owned(); space_parts.len() - common];
    parts.extend(
        project_parts[common..]
            .iter()
            .map(|part| part.as_os_str().to_string_lossy().into_owned()),
    );
    if parts.is_empty() {
        ".".to_owned()
    } else {
        parts.join("/")
    }
}

pub fn resolve_project_root(space_root: &Path, stored: &str) -> PathBuf {
    let path = Path::new(stored);
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        stored
            .split('/')
            .filter(|segment| !segment.is_empty())
            .fold(space_root.to_path_buf(), |path, segment| path.join(segment))
    }
}

pub fn research_description() -> &'static SpaceDescription {
    static RESEARCH: OnceLock<SpaceDescription> = OnceLock::new();
    RESEARCH.get_or_init(SpaceDescription::research)
}

fn folder_problem(folder: &str) -> Option<String> {
    let trimmed = folder.trim();
    if trimmed.is_empty() {
        return Some("is empty".to_owned());
    }
    if trimmed != folder {
        return Some("starts or ends with a space".to_owned());
    }
    if folder.starts_with('.') {
        return Some("starts with a dot".to_owned());
    }
    if file_stem_for_title(folder) != folder {
        return Some(
            "contains characters that cannot be part of a folder name, such as / : # [ ]"
                .to_owned(),
        );
    }
    for reserved in [BOARDS_FOLDER, ATTACHMENTS_FOLDER] {
        if folder.eq_ignore_ascii_case(reserved) {
            return Some(format!("is reserved for {}", reserved.to_lowercase()));
        }
    }
    for kind in BuiltinKind::ALL {
        if folder.eq_ignore_ascii_case(kind.folder()) {
            return Some(format!(
                "is reserved for the built-in {} type",
                kind.as_str()
            ));
        }
    }
    None
}

struct Reader {
    problems: Vec<String>,
}

impl Reader {
    fn problem(&mut self, message: impl Into<String>) {
        self.problems.push(message.into());
    }

    fn text(&mut self, entry: &mut Mapping, key: &str, owner: &str) -> Option<String> {
        let value = entry.shift_remove(key)?;
        match value {
            Value::Null => None,
            Value::String(text) => {
                let trimmed = text.trim();
                (!trimmed.is_empty()).then(|| trimmed.to_owned())
            }
            Value::Number(number) => Some(number.to_string()),
            Value::Bool(flag) => Some(flag.to_string()),
            _ => {
                self.problem(format!("{owner}: '{key}' must be text"));
                None
            }
        }
    }

    fn flag(&mut self, entry: &mut Mapping, key: &str, owner: &str) -> bool {
        match entry.shift_remove(key) {
            None | Some(Value::Null) => false,
            Some(Value::Bool(flag)) => flag,
            Some(Value::String(text)) => match crate::schema::parse_checkbox(&text) {
                Some(flag) => flag,
                None => {
                    self.problem(format!("{owner}: '{key}' must be true or false"));
                    false
                }
            },
            Some(_) => {
                self.problem(format!("{owner}: '{key}' must be true or false"));
                false
            }
        }
    }

    fn sequence(&mut self, entry: &mut Mapping, key: &str, owner: &str) -> Vec<Value> {
        match entry.shift_remove(key) {
            None | Some(Value::Null) => Vec::new(),
            Some(Value::Sequence(items)) => items,
            Some(_) => {
                self.problem(format!("{owner}: '{key}' must be a list"));
                Vec::new()
            }
        }
    }

    fn field(&mut self, value: Value, owner: &str) -> Option<FieldDefinition> {
        let Value::Mapping(mut entry) = value else {
            self.problem(format!(
                "{owner}: every field must be a mapping with a name and a kind"
            ));
            return None;
        };
        let Some(name) = self.text(&mut entry, "name", owner) else {
            self.problem(format!("{owner}: a field has no name"));
            return None;
        };
        let owner = format!("{owner}, field '{name}'");
        if !is_identifier(&name) {
            self.problem(format!(
                "{owner}: the name must use lowercase letters, digits and underscores, starting with a letter"
            ));
        }
        if RESERVED_FIELD_NAMES.contains(&name.as_str()) {
            self.problem(format!("{owner}: '{name}' is reserved for every object"));
        }
        let label = self.text(&mut entry, "label", &owner);
        let kind = match self.text(&mut entry, "kind", &owner) {
            Some(text) => match FieldKind::parse(&text) {
                Some(kind) => kind,
                None => {
                    let known: Vec<&str> =
                        FieldKind::ALL.iter().map(|kind| kind.as_str()).collect();
                    self.problem(format!(
                        "{owner}: unknown kind '{text}', expected one of: {}",
                        known.join(", ")
                    ));
                    FieldKind::Text
                }
            },
            None => {
                self.problem(format!("{owner}: the field needs a kind"));
                FieldKind::Text
            }
        };
        let raw_choices = self.sequence(&mut entry, "choices", &owner);
        let default = self.text(&mut entry, "default", &owner);
        let mut field = FieldDefinition::new(&name, kind);
        field.label = label;
        if kind == FieldKind::Choice {
            let mut choices: Vec<String> = Vec::new();
            for choice in raw_choices {
                match crate::schema::scalar_text(&choice) {
                    Some(text) => {
                        let cleaned = text.trim().to_lowercase();
                        if !cleaned.is_empty() && !choices.contains(&cleaned) {
                            choices.push(cleaned);
                        }
                    }
                    None => self.problem(format!("{owner}: every choice must be text")),
                }
            }
            if choices.is_empty() {
                self.problem(format!("{owner}: a choice field needs a list of choices"));
            }
            if let Some(default) = default {
                let default = default.to_lowercase();
                if choices.contains(&default) {
                    field.default_choice = Some(default);
                } else {
                    self.problem(format!(
                        "{owner}: the default '{default}' is not one of the choices"
                    ));
                }
            }
            field.choices = choices;
        } else {
            if !raw_choices.is_empty() {
                entry.insert(Value::from("choices"), Value::Sequence(raw_choices));
            }
            if let Some(default) = default {
                entry.insert(Value::from("default"), Value::from(default));
            }
        }
        field.extra = entry;
        Some(field)
    }

    fn type_definition(&mut self, value: Value, position: usize) -> Option<TypeDefinition> {
        let Value::Mapping(mut entry) = value else {
            self.problem(format!("type {}: must be a mapping", position + 1));
            return None;
        };
        let owner = format!("type {}", position + 1);
        let Some(raw_id) = self.text(&mut entry, "id", &owner) else {
            self.problem(format!("{owner}: the type has no id"));
            return None;
        };
        let owner = format!("type '{raw_id}'");
        if !is_identifier(&raw_id) {
            self.problem(format!(
                "{owner}: the id must use lowercase letters, digits and underscores, starting with a letter"
            ));
            return None;
        }
        let id = ObjectType::parse(&raw_id)?;
        let builtin = match self.text(&mut entry, "builtin", &owner) {
            Some(text) => match BuiltinKind::parse(&text) {
                Some(kind) if kind.as_str() == raw_id => Some(kind),
                Some(kind) => {
                    self.problem(format!(
                        "{owner}: a built-in {} type must have the id '{}'",
                        kind.as_str(),
                        kind.as_str()
                    ));
                    None
                }
                None => {
                    self.problem(format!(
                        "{owner}: unknown built-in '{text}', expected paper, concept, idea or direction"
                    ));
                    None
                }
            },
            None => id.builtin(),
        };
        let mut definition = match builtin {
            Some(kind) => TypeDefinition::builtin(kind),
            None => TypeDefinition::custom(id, "", "", ""),
        };
        definition.name = self.text(&mut entry, "name", &owner);
        definition.singular = self.text(&mut entry, "singular", &owner);
        let folder = self.text(&mut entry, "folder", &owner);
        match (builtin, folder) {
            (Some(kind), Some(folder)) if !folder.eq_ignore_ascii_case(kind.folder()) => {
                self.problem(format!(
                    "{owner}: the folder of a built-in {} type is always {}",
                    kind.as_str(),
                    kind.folder()
                ));
            }
            (Some(_), _) => {}
            (None, Some(folder)) => {
                if let Some(reason) = folder_problem(&folder) {
                    self.problem(format!("{owner}: the folder '{folder}' {reason}"));
                }
                definition.folder = folder;
            }
            (None, None) => self.problem(format!("{owner}: a custom type needs a folder")),
        }
        if builtin.is_none() {
            if definition.name.is_none() {
                self.problem(format!("{owner}: a custom type needs a name"));
            }
            if definition.singular.is_none() {
                self.problem(format!("{owner}: a custom type needs a singular name"));
            }
        }
        if let Some(icon) = self.text(&mut entry, "icon", &owner) {
            definition.icon = icon;
        }
        if let Some(color) = self.text(&mut entry, "color", &owner)
            && let Some(color) = TypeColor::parse(&color)
        {
            definition.color = color;
        }
        if let Some(view) = self.text(&mut entry, "view", &owner) {
            match TypeView::parse(&view) {
                Some(view) => definition.view = view,
                None => self.problem(format!(
                    "{owner}: unknown view '{view}', expected list, table or kanban"
                )),
            }
        }
        definition.group_by = self.text(&mut entry, "group_by", &owner);
        definition.hidden = self.flag(&mut entry, "hidden", &owner);
        for field in self.sequence(&mut entry, "fields", &owner) {
            let Some(field) = self.field(field, &owner) else {
                continue;
            };
            if let Some(existing) = definition.field(&field.name) {
                if existing.builtin {
                    self.problem(format!(
                        "{owner}: the field '{}' is built in and cannot be changed",
                        field.name
                    ));
                } else {
                    self.problem(format!(
                        "{owner}: the field '{}' is listed twice",
                        field.name
                    ));
                }
                continue;
            }
            definition.fields.push(field);
        }
        if let Some(group_by) = &definition.group_by {
            match definition.field(group_by) {
                Some(field) if field.kind == FieldKind::Choice => {}
                Some(_) => self.problem(format!(
                    "{owner}: group_by '{group_by}' must name a choice field"
                )),
                None => self.problem(format!(
                    "{owner}: group_by '{group_by}' is not a field of this type"
                )),
            }
        }
        definition.extra = entry;
        Some(definition)
    }
}

impl SpaceDescription {
    pub fn research() -> Self {
        Self {
            version: SPACE_VERSION,
            preset: Some(SpacePreset::Research.as_str().to_owned()),
            types: BuiltinKind::ALL
                .into_iter()
                .map(TypeDefinition::builtin)
                .collect(),
            project: None,
            extra: Mapping::new(),
        }
    }

    pub fn parse(text: &str) -> Result<Self, Vec<String>> {
        let value: Value = serde_yaml::from_str(text)
            .map_err(|error| vec![format!("space.yaml is not valid YAML: {error}")])?;
        let mut root = match value {
            Value::Mapping(root) => root,
            Value::Null => return Err(vec!["space.yaml is empty".to_owned()]),
            _ => return Err(vec!["space.yaml must be a mapping".to_owned()]),
        };
        let mut reader = Reader {
            problems: Vec::new(),
        };
        let version = match root.shift_remove("version") {
            None | Some(Value::Null) => SPACE_VERSION,
            Some(Value::Number(number)) => match number.as_u64() {
                Some(version) if version == u64::from(SPACE_VERSION) => SPACE_VERSION,
                Some(version) if version > u64::from(SPACE_VERSION) => {
                    reader.problem(format!(
                        "space.yaml version {version} is newer than this Plec understands, update Plec"
                    ));
                    SPACE_VERSION
                }
                _ => {
                    reader.problem(format!("unknown space.yaml version {number}"));
                    SPACE_VERSION
                }
            },
            Some(_) => {
                reader.problem("version must be a number");
                SPACE_VERSION
            }
        };
        let preset = reader.text(&mut root, "preset", "space.yaml");
        let raw_types = reader.sequence(&mut root, "types", "space.yaml");
        if raw_types.is_empty() {
            reader.problem("space.yaml lists no types");
        }
        let mut types: Vec<TypeDefinition> = Vec::new();
        for (position, raw) in raw_types.into_iter().enumerate() {
            let Some(definition) = reader.type_definition(raw, position) else {
                continue;
            };
            if types.iter().any(|known| known.id == definition.id) {
                reader.problem(format!(
                    "type '{}' is listed twice, every id must be unique",
                    definition.id
                ));
                continue;
            }
            if let Some(other) = types
                .iter()
                .find(|known| known.folder.eq_ignore_ascii_case(&definition.folder))
                && !definition.folder.is_empty()
            {
                reader.problem(format!(
                    "types '{}' and '{}' share the folder '{}', every type needs its own folder",
                    other.id, definition.id, definition.folder
                ));
                continue;
            }
            types.push(definition);
        }
        let project = match root.shift_remove("project") {
            None | Some(Value::Null) => None,
            Some(Value::Mapping(mut entry)) => {
                let root_path = reader.text(&mut entry, "root", "project");
                Some(ProjectSettings {
                    root: root_path,
                    extra: entry,
                })
            }
            Some(_) => {
                reader.problem("project must be a mapping");
                None
            }
        };
        if !reader.problems.is_empty() {
            return Err(reader.problems);
        }
        Ok(Self {
            version,
            preset,
            types,
            project,
            extra: root,
        })
    }

    pub fn validate(&self) -> Result<(), Vec<String>> {
        Self::parse(&self.render()).map(|_| ())
    }

    pub fn render(&self) -> String {
        let mut root = Mapping::new();
        root.insert(Value::from("version"), Value::from(self.version));
        if let Some(preset) = &self.preset {
            root.insert(Value::from("preset"), Value::from(preset.as_str()));
        }
        root.insert(
            Value::from("types"),
            Value::Sequence(self.types.iter().map(render_type).collect()),
        );
        if let Some(project) = &self.project {
            let mut entry = Mapping::new();
            if let Some(path) = &project.root {
                entry.insert(Value::from("root"), Value::from(path.as_str()));
            }
            extend(&mut entry, &project.extra);
            root.insert(Value::from("project"), Value::Mapping(entry));
        }
        extend(&mut root, &self.extra);
        serde_yaml::to_string(&Value::Mapping(root)).unwrap_or_default()
    }

    pub fn type_definition(&self, id: &ObjectType) -> Option<&TypeDefinition> {
        self.types.iter().find(|definition| definition.id == *id)
    }

    pub fn type_for_folder(&self, folder: &str) -> Option<&TypeDefinition> {
        self.types
            .iter()
            .find(|definition| definition.folder.eq_ignore_ascii_case(folder))
    }

    pub fn resolve_type(&self, text: &str) -> Option<ObjectType> {
        let wanted = ObjectType::parse(text)?;
        self.type_definition(&wanted)
            .map(|definition| definition.id.clone())
    }

    pub fn has_type(&self, id: &ObjectType) -> bool {
        self.type_definition(id).is_some()
    }

    pub fn type_ids(&self) -> Vec<ObjectType> {
        self.types
            .iter()
            .map(|definition| definition.id.clone())
            .collect()
    }

    pub fn fields_of(&self, id: &ObjectType) -> &[FieldDefinition] {
        self.type_definition(id)
            .map_or(&[], |definition| definition.fields.as_slice())
    }

    pub fn folder_of(&self, id: &ObjectType) -> Option<&str> {
        self.type_definition(id)
            .map(|definition| definition.folder.as_str())
    }

    pub fn is_content_folder(&self, folder: &str) -> bool {
        folder.eq_ignore_ascii_case(BOARDS_FOLDER) || self.type_for_folder(folder).is_some()
    }

    pub fn classify(&self, relative: &str) -> Option<VaultFileKind> {
        let segments: Vec<&str> = relative.split('/').collect();
        if segments.len() < 2 || segments.iter().any(|segment| segment.starts_with('.')) {
            return None;
        }
        let file_name = Path::new(segments.last()?);
        let extension = file_name
            .extension()
            .and_then(|found| found.to_str())
            .unwrap_or("");
        if segments[0].eq_ignore_ascii_case(BOARDS_FOLDER) {
            return extension
                .eq_ignore_ascii_case(BOARD_EXTENSION)
                .then_some(VaultFileKind::Board);
        }
        let definition = self.type_for_folder(segments[0])?;
        extension
            .eq_ignore_ascii_case(OBJECT_EXTENSION)
            .then(|| VaultFileKind::Object(definition.id.clone()))
    }

    pub fn conform_fields(&self, id: &ObjectType, fields: &mut FieldMap) {
        for definition in self.fields_of(id) {
            if let Some(value) = fields.remove(&definition.name)
                && let Some(conformed) = conform_value(definition, value)
            {
                fields.insert(definition.name.clone(), conformed);
            }
        }
    }

    pub fn indexes_like(&self, other: &SpaceDescription) -> bool {
        let structure = |description: &SpaceDescription| {
            type Field = (String, FieldKind, Vec<String>, Option<String>);
            let mut types: Vec<(String, String, Vec<Field>)> = description
                .types
                .iter()
                .map(|definition| {
                    let fields = definition
                        .fields
                        .iter()
                        .map(|field| {
                            (
                                field.name.clone(),
                                field.kind,
                                field.choices.clone(),
                                field.default_choice.clone(),
                            )
                        })
                        .collect();
                    (
                        definition.id.to_string(),
                        definition.folder.to_lowercase(),
                        fields,
                    )
                })
                .collect();
            types.sort_by(|first, second| first.0.cmp(&second.0));
            types
        };
        structure(self) == structure(other)
    }

    pub fn is_research(&self) -> bool {
        let research = research_description();
        self.types == research.types && self.project.is_none()
    }

    pub fn preset(preset: SpacePreset, language: Language) -> Self {
        match preset {
            SpacePreset::Research => Self::research(),
            SpacePreset::Project => project_preset(language),
            SpacePreset::Blank => blank_preset(language),
        }
    }

    pub fn carry_extras_from(&mut self, previous: &SpaceDescription) {
        if self.extra.is_empty() {
            self.extra = previous.extra.clone();
        }
        if let (Some(project), Some(before)) = (&mut self.project, &previous.project)
            && project.extra.is_empty()
        {
            project.extra = before.extra.clone();
        }
        for definition in &mut self.types {
            let Some(before) = previous.type_definition(&definition.id) else {
                continue;
            };
            if definition.extra.is_empty() {
                definition.extra = before.extra.clone();
            }
            for field in &mut definition.fields {
                if let Some(known) = before.field(&field.name)
                    && field.extra.is_empty()
                {
                    field.extra = known.extra.clone();
                }
            }
        }
    }
}

fn extend(target: &mut Mapping, extra: &Mapping) {
    for (key, value) in extra {
        if !target.contains_key(key) {
            target.insert(key.clone(), value.clone());
        }
    }
}

fn render_type(definition: &TypeDefinition) -> Value {
    let mut entry = Mapping::new();
    entry.insert(Value::from("id"), Value::from(definition.id.as_str()));
    if let Some(kind) = definition.builtin {
        entry.insert(Value::from("builtin"), Value::from(kind.as_str()));
    }
    if let Some(name) = &definition.name {
        entry.insert(Value::from("name"), Value::from(name.as_str()));
    }
    if let Some(singular) = &definition.singular {
        entry.insert(Value::from("singular"), Value::from(singular.as_str()));
    }
    if definition.builtin.is_none() {
        entry.insert(
            Value::from("folder"),
            Value::from(definition.folder.as_str()),
        );
    }
    if definition.icon != definition.default_icon() {
        entry.insert(Value::from("icon"), Value::from(definition.icon.as_str()));
    }
    if definition.color != definition.default_color() {
        entry.insert(Value::from("color"), Value::from(definition.color.as_str()));
    }
    if definition.view != TypeView::List {
        entry.insert(Value::from("view"), Value::from(definition.view.as_str()));
    }
    if let Some(group_by) = &definition.group_by {
        entry.insert(Value::from("group_by"), Value::from(group_by.as_str()));
    }
    if definition.hidden {
        entry.insert(Value::from("hidden"), Value::from(true));
    }
    let added: Vec<Value> = definition
        .fields
        .iter()
        .filter(|field| !field.builtin)
        .map(render_field)
        .collect();
    if !added.is_empty() {
        entry.insert(Value::from("fields"), Value::Sequence(added));
    }
    extend(&mut entry, &definition.extra);
    Value::Mapping(entry)
}

fn render_field(field: &FieldDefinition) -> Value {
    let mut entry = Mapping::new();
    entry.insert(Value::from("name"), Value::from(field.name.as_str()));
    if let Some(label) = &field.label {
        entry.insert(Value::from("label"), Value::from(label.as_str()));
    }
    entry.insert(Value::from("kind"), Value::from(field.kind.as_str()));
    if field.kind == FieldKind::Choice {
        entry.insert(
            Value::from("choices"),
            Value::Sequence(
                field
                    .choices
                    .iter()
                    .map(|choice| Value::from(choice.as_str()))
                    .collect(),
            ),
        );
        if let Some(default) = &field.default_choice {
            entry.insert(Value::from("default"), Value::from(default.as_str()));
        }
    }
    extend(&mut entry, &field.extra);
    Value::Mapping(entry)
}

fn localized<'a>(language: Language, english: &'a str, russian: &'a str) -> &'a str {
    match language {
        Language::English => english,
        Language::Russian => russian,
    }
}

fn labelled(name: &str, kind: FieldKind, label: &str) -> FieldDefinition {
    let mut field = FieldDefinition::new(name, kind);
    field.label = Some(label.to_owned());
    field
}

fn choice_field(name: &str, label: &str, choices: &[&str], default: &str) -> FieldDefinition {
    let mut field = labelled(name, FieldKind::Choice, label);
    field.choices = choices.iter().map(|choice| (*choice).to_owned()).collect();
    field.default_choice = Some(default.to_owned());
    field
}

struct PresetType<'a> {
    id: &'a str,
    names: [(&'a str, &'a str); 2],
    folder: &'a str,
    icon: &'a str,
    color: TypeColor,
}

fn preset_type(language: Language, spec: &PresetType<'_>) -> TypeDefinition {
    let (english, russian) = (spec.names[0], spec.names[1]);
    let (name, singular) = match language {
        Language::English => english,
        Language::Russian => russian,
    };
    let id = ObjectType::parse(spec.id).unwrap_or(ObjectType::IDEA);
    let mut definition = TypeDefinition::custom(id, name, singular, spec.folder);
    definition.icon = spec.icon.to_owned();
    definition.color = spec.color;
    definition
}

fn project_preset(language: Language) -> SpaceDescription {
    let sources = labelled(
        "sources",
        FieldKind::List,
        localized(language, "Sources", "Источники"),
    );
    let verified = labelled(
        "verified",
        FieldKind::Text,
        localized(language, "Verified at commit", "Проверено на коммите"),
    );
    let status = localized(language, "Status", "Статус");
    let mut overview = preset_type(
        language,
        &PresetType {
            id: "overview",
            names: [("Overview", "Overview"), ("Обзор", "Обзор")],
            folder: "Overview",
            icon: "text.book.closed",
            color: TypeColor::Blue,
        },
    );
    overview.fields = vec![sources.clone(), verified.clone()];
    let mut module = preset_type(
        language,
        &PresetType {
            id: "module",
            names: [("Modules", "Module"), ("Модули", "Модуль")],
            folder: "Modules",
            icon: "shippingbox",
            color: TypeColor::Teal,
        },
    );
    module.fields = vec![sources.clone(), verified.clone()];
    let mut decision = preset_type(
        language,
        &PresetType {
            id: "decision",
            names: [("Decisions", "Decision"), ("Решения", "Решение")],
            folder: "Decisions",
            icon: "checkmark.seal",
            color: TypeColor::Purple,
        },
    );
    decision.fields = vec![
        choice_field(
            "status",
            status,
            &["proposed", "accepted", "superseded"],
            "accepted",
        ),
        sources.clone(),
        verified.clone(),
    ];
    let mut term = preset_type(
        language,
        &PresetType {
            id: "term",
            names: [("Terms", "Term"), ("Термины", "Термин")],
            folder: "Terms",
            icon: "character.book.closed",
            color: TypeColor::Orange,
        },
    );
    term.fields = vec![
        labelled(
            "aliases",
            FieldKind::List,
            localized(language, "Aliases", "Синонимы"),
        ),
        sources.clone(),
        verified,
    ];
    let mut task = preset_type(
        language,
        &PresetType {
            id: "task",
            names: [("Tasks", "Task"), ("Задачи", "Задача")],
            folder: "Tasks",
            icon: "checklist",
            color: TypeColor::Green,
        },
    );
    task.view = TypeView::Kanban;
    task.fields = vec![
        choice_field("status", status, &["todo", "doing", "done"], "todo"),
        sources,
    ];
    SpaceDescription {
        version: SPACE_VERSION,
        preset: Some(SpacePreset::Project.as_str().to_owned()),
        types: vec![overview, module, decision, term, task],
        project: Some(ProjectSettings::default()),
        extra: Mapping::new(),
    }
}

fn blank_preset(language: Language) -> SpaceDescription {
    let note = preset_type(
        language,
        &PresetType {
            id: "note",
            names: [("Notes", "Note"), ("Заметки", "Заметка")],
            folder: "Notes",
            icon: "note.text",
            color: TypeColor::Yellow,
        },
    );
    SpaceDescription {
        version: SPACE_VERSION,
        preset: Some(SpacePreset::Blank.as_str().to_owned()),
        types: vec![note],
        project: None,
        extra: Mapping::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PROJECT_YAML: &str = "\
version: 1
preset: project
types:
  - id: paper
    builtin: paper
  - id: task
    name: Tasks
    singular: Task
    folder: Tasks
    icon: checkmark.circle
    color: green
    view: kanban
    group_by: status
    fields:
      - name: status
        kind: choice
        choices: [todo, doing, done]
        default: todo
      - name: due
        label: Due date
        kind: date
      - name: done
        kind: checkbox
project:
  root: ../my-app
";

    fn problems_of(text: &str) -> Vec<String> {
        SpaceDescription::parse(text).expect_err("invalid description")
    }

    #[test]
    fn the_example_from_the_design_is_read() {
        let description = SpaceDescription::parse(PROJECT_YAML).expect("valid");
        assert_eq!(description.preset.as_deref(), Some("project"));
        assert_eq!(description.types.len(), 2);
        let paper = &description.types[0];
        assert_eq!(paper.builtin, Some(BuiltinKind::Paper));
        assert_eq!(paper.folder, "Papers");
        assert_eq!(paper.fields.len(), 13);
        let task = &description.types[1];
        assert_eq!(task.id.as_str(), "task");
        assert_eq!(task.view, TypeView::Kanban);
        assert_eq!(task.color, TypeColor::Green);
        assert_eq!(
            task.kanban_field().map(|field| field.name.as_str()),
            Some("status")
        );
        let names: Vec<&str> = task
            .fields
            .iter()
            .map(|field| field.name.as_str())
            .collect();
        assert_eq!(names, vec!["status", "due", "done"]);
        assert_eq!(task.fields[1].label.as_deref(), Some("Due date"));
        assert_eq!(task.fields[1].kind, FieldKind::Date);
        assert_eq!(task.fields[0].default_choice.as_deref(), Some("todo"));
        assert_eq!(
            description
                .project
                .as_ref()
                .and_then(|project| project.root.as_deref()),
            Some("../my-app")
        );
    }

    #[test]
    fn rendering_reads_back_to_the_same_description() {
        let description = SpaceDescription::parse(PROJECT_YAML).expect("valid");
        let rendered = description.render();
        let reparsed = SpaceDescription::parse(&rendered).expect("rendered text is valid");
        assert_eq!(reparsed, description);
        assert_eq!(reparsed.render(), rendered);
        for preset in SpacePreset::ALL {
            for language in [Language::English, Language::Russian] {
                let description = SpaceDescription::preset(preset, language);
                assert_eq!(
                    SpaceDescription::parse(&description.render()).expect("preset is valid"),
                    description
                );
            }
        }
    }

    #[test]
    fn unknown_keys_are_kept_when_rendering() {
        let text = "version: 1\nfuture: [1, 2]\ntypes:\n- id: note\n  name: Notes\n  singular: Note\n  folder: Notes\n  sort: title\n  fields:\n  - name: mood\n    kind: text\n    width: 3\n";
        let description = SpaceDescription::parse(text).expect("valid");
        let rendered = description.render();
        assert!(rendered.contains("future:"), "{rendered}");
        assert!(rendered.contains("sort: title"), "{rendered}");
        assert!(rendered.contains("width: 3"), "{rendered}");
    }

    #[test]
    fn broken_descriptions_report_every_problem() {
        assert!(problems_of("types: [unclosed")[0].contains("not valid YAML"));
        assert!(problems_of("")[0].contains("empty"));
        let duplicate = problems_of(
            "types:\n- id: note\n  name: A\n  singular: A\n  folder: A\n- id: note\n  name: B\n  singular: B\n  folder: B\n",
        );
        assert!(duplicate[0].contains("listed twice"), "{duplicate:?}");
        let kind = problems_of(
            "types:\n- id: note\n  name: A\n  singular: A\n  folder: A\n  fields:\n  - name: x\n    kind: rich\n",
        );
        assert!(kind[0].contains("unknown kind 'rich'"), "{kind:?}");
        let folderless = problems_of("types:\n- id: note\n  name: A\n  singular: A\n");
        assert!(folderless[0].contains("needs a folder"), "{folderless:?}");
        let shared = problems_of(
            "types:\n- id: one\n  name: A\n  singular: A\n  folder: Notes\n- id: two\n  name: B\n  singular: B\n  folder: notes\n",
        );
        assert!(shared[0].contains("share the folder"), "{shared:?}");
        let builtin_field =
            problems_of("types:\n- id: paper\n  fields:\n  - name: status\n    kind: text\n");
        assert!(builtin_field[0].contains("built in"), "{builtin_field:?}");
        let reserved = problems_of(
            "types:\n- id: note\n  name: A\n  singular: A\n  folder: A\n  fields:\n  - name: tags\n    kind: list\n",
        );
        assert!(reserved[0].contains("reserved"), "{reserved:?}");
        let slug = problems_of("types:\n- id: My Type\n  name: A\n  singular: A\n  folder: A\n");
        assert!(slug[0].contains("lowercase"), "{slug:?}");
        let group = problems_of(
            "types:\n- id: note\n  name: A\n  singular: A\n  folder: A\n  group_by: mood\n  fields:\n  - name: mood\n    kind: text\n",
        );
        assert!(group[0].contains("choice field"), "{group:?}");
        let choices = problems_of(
            "types:\n- id: note\n  name: A\n  singular: A\n  folder: A\n  fields:\n  - name: mood\n    kind: choice\n    default: calm\n",
        );
        assert_eq!(choices.len(), 2, "{choices:?}");
        let reserved_folder =
            problems_of("types:\n- id: note\n  name: A\n  singular: A\n  folder: Boards\n");
        assert!(
            reserved_folder[0].contains("reserved"),
            "{reserved_folder:?}"
        );
        let builtin_folder =
            problems_of("types:\n- id: note\n  name: A\n  singular: A\n  folder: ideas\n");
        assert!(
            builtin_folder[0].contains("built-in idea type"),
            "{builtin_folder:?}"
        );
        let newer = problems_of("version: 2\ntypes:\n- id: idea\n");
        assert!(newer[0].contains("newer"), "{newer:?}");
        let moved = problems_of("types:\n- id: paper\n  folder: Articles\n");
        assert!(moved[0].contains("always Papers"), "{moved:?}");
        let view = problems_of("types:\n- id: idea\n  view: board\n");
        assert!(view[0].contains("unknown view"), "{view:?}");
    }

    #[test]
    fn built_in_ids_need_no_builtin_key_and_cosmetics_fall_back() {
        let description =
            SpaceDescription::parse("types:\n- id: idea\n  color: plaid\n  hidden: yes\n")
                .expect("valid");
        let idea = &description.types[0];
        assert_eq!(idea.builtin, Some(BuiltinKind::Idea));
        assert_eq!(idea.color, TypeColor::Orange);
        assert!(idea.hidden);
        assert_eq!(idea.display_name(Language::Russian), "Идеи");
        assert_eq!(idea.display_singular(Language::English), "Idea");
    }

    #[test]
    fn files_are_classified_by_the_folders_of_the_description() {
        let description = SpaceDescription::parse(PROJECT_YAML).expect("valid");
        let task = ObjectType::parse("task").expect("task");
        assert_eq!(
            description.classify("Tasks/Ship it.md"),
            Some(VaultFileKind::Object(task))
        );
        assert_eq!(
            description.classify("papers/deep/A.MD"),
            Some(VaultFileKind::Object(ObjectType::PAPER))
        );
        assert_eq!(description.classify("Ideas/A.md"), None);
        assert_eq!(description.classify("Tasks/.hidden.md"), None);
        assert_eq!(description.classify("space.yaml"), None);
        assert_eq!(
            description.classify("Boards/Plan.canvas"),
            Some(VaultFileKind::Board)
        );
        assert!(description.is_content_folder("tasks"));
        assert!(!description.is_content_folder("Ideas"));
    }

    #[test]
    fn the_research_description_is_the_four_built_in_types() {
        let research = SpaceDescription::research();
        assert!(research.is_research());
        let ids: Vec<&str> = research.types.iter().map(|kind| kind.id.as_str()).collect();
        assert_eq!(ids, vec!["paper", "concept", "idea", "direction"]);
        let rendered = research.render();
        assert_eq!(SpaceDescription::parse(&rendered).expect("valid"), research);
        assert!(!SpaceDescription::preset(SpacePreset::Blank, Language::English).is_research());
    }

    #[test]
    fn presets_use_english_folders_and_localized_names() {
        let project = SpaceDescription::preset(SpacePreset::Project, Language::Russian);
        let names: Vec<String> = project
            .types
            .iter()
            .map(|definition| definition.display_name(Language::Russian))
            .collect();
        assert_eq!(
            names,
            vec!["Обзор", "Модули", "Решения", "Термины", "Задачи"]
        );
        let folders: Vec<&str> = project
            .types
            .iter()
            .map(|definition| definition.folder.as_str())
            .collect();
        assert_eq!(
            folders,
            vec!["Overview", "Modules", "Decisions", "Terms", "Tasks"]
        );
        for definition in &project.types {
            let fields: Vec<&str> = definition
                .fields
                .iter()
                .map(|field| field.name.as_str())
                .collect();
            assert!(fields.contains(&"sources"), "{}", definition.id);
            assert_eq!(
                fields.contains(&"verified"),
                definition.id.as_str() != "task",
                "{}",
                definition.id
            );
        }
        let task = project
            .type_definition(&ObjectType::parse("task").expect("task"))
            .expect("task type");
        assert_eq!(task.view, TypeView::Kanban);
        assert_eq!(task.fields[0].default_choice.as_deref(), Some("todo"));
        let decision = project
            .type_definition(&ObjectType::parse("decision").expect("decision"))
            .expect("decision type");
        assert_eq!(
            decision.fields[0].default_choice.as_deref(),
            Some("accepted")
        );
        let blank = SpaceDescription::preset(SpacePreset::Blank, Language::English);
        assert_eq!(blank.types.len(), 1);
        assert_eq!(blank.types[0].folder, "Notes");
        assert_eq!(blank.types[0].display_singular(Language::English), "Note");
    }
}
