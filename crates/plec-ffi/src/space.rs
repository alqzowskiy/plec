use std::path::PathBuf;
use std::sync::Arc;

use plec_core as core;

use crate::error::PlecOutcome;
use crate::types::{FieldKind, FieldPlacement, Language, ObjectType};
use crate::workspace::Workspace;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum BuiltinKind {
    Paper,
    Concept,
    Idea,
    Direction,
}

mirror_enum!(
    BuiltinKind,
    core::BuiltinKind,
    [Paper, Concept, Idea, Direction]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum SpacePreset {
    Research,
    Project,
    Blank,
}

mirror_enum!(SpacePreset, core::SpacePreset, [Research, Project, Blank]);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum TypeView {
    List,
    Table,
    Kanban,
}

mirror_enum!(TypeView, core::TypeView, [List, Table, Kanban]);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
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

mirror_enum!(
    TypeColor,
    core::TypeColor,
    [
        Blue, Green, Orange, Purple, Pink, Red, Yellow, Teal, Gray, Brown
    ]
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum DescriptionSource {
    Builtin,
    File,
    Cache,
    Fallback,
}

mirror_enum!(
    DescriptionSource,
    core::DescriptionSource,
    [Builtin, File, Cache, Fallback]
);

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FieldDefinition {
    pub name: String,
    pub label: Option<String>,
    pub display_label: String,
    pub kind: FieldKind,
    pub choices: Vec<String>,
    pub default_choice: Option<String>,
    pub placement: FieldPlacement,
    pub builtin: bool,
}

impl From<&core::FieldDefinition> for FieldDefinition {
    fn from(field: &core::FieldDefinition) -> Self {
        Self {
            name: field.name.clone(),
            label: field.label.clone(),
            display_label: field.display_label(),
            kind: field.kind.into(),
            choices: field.choices.clone(),
            default_choice: field.default_choice.clone(),
            placement: field.placement.into(),
            builtin: field.builtin,
        }
    }
}

impl From<FieldDefinition> for core::FieldDefinition {
    fn from(field: FieldDefinition) -> Self {
        let mut definition = core::FieldDefinition::new(&field.name, field.kind.into());
        definition.label = field.label;
        definition.choices = field.choices;
        definition.default_choice = field.default_choice;
        definition
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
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
    pub kanban_field: Option<String>,
    pub hidden: bool,
    pub fields: Vec<FieldDefinition>,
}

impl From<&core::TypeDefinition> for TypeDefinition {
    fn from(definition: &core::TypeDefinition) -> Self {
        Self {
            id: definition.id.clone(),
            builtin: definition.builtin.map(Into::into),
            name: definition.name.clone(),
            singular: definition.singular.clone(),
            folder: definition.folder.clone(),
            icon: definition.icon.clone(),
            color: definition.color.into(),
            view: definition.view.into(),
            group_by: definition.group_by.clone(),
            kanban_field: definition.kanban_field().map(|field| field.name.clone()),
            hidden: definition.hidden,
            fields: definition.fields.iter().map(Into::into).collect(),
        }
    }
}

impl From<TypeDefinition> for core::TypeDefinition {
    fn from(definition: TypeDefinition) -> Self {
        let mut converted = match definition.builtin {
            Some(kind) => core::TypeDefinition::builtin(kind.into()),
            None => core::TypeDefinition::custom(definition.id.clone(), "", "", &definition.folder),
        };
        converted.id = definition.id;
        converted.name = definition.name;
        converted.singular = definition.singular;
        converted.icon = definition.icon;
        converted.color = definition.color.into();
        converted.view = definition.view.into();
        converted.group_by = definition.group_by;
        converted.hidden = definition.hidden;
        converted.fields.extend(
            definition
                .fields
                .into_iter()
                .filter(|field| !field.builtin)
                .map(Into::into),
        );
        converted
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpaceDescription {
    pub version: u32,
    pub preset: Option<String>,
    pub types: Vec<TypeDefinition>,
    pub project_root: Option<String>,
}

impl From<&core::SpaceDescription> for SpaceDescription {
    fn from(description: &core::SpaceDescription) -> Self {
        Self {
            version: description.version,
            preset: description.preset.clone(),
            types: description.types.iter().map(Into::into).collect(),
            project_root: description
                .project
                .as_ref()
                .and_then(|project| project.root.clone()),
        }
    }
}

impl SpaceDescription {
    fn into_core(self, previous: &core::SpaceDescription) -> core::SpaceDescription {
        let project = match (self.project_root, &previous.project) {
            (Some(root), before) => Some(core::ProjectSettings {
                root: Some(root),
                ..before.clone().unwrap_or_default()
            }),
            (None, Some(before)) => Some(core::ProjectSettings {
                root: None,
                ..before.clone()
            }),
            (None, None) => None,
        };
        core::SpaceDescription {
            version: self.version,
            preset: self.preset,
            types: self.types.into_iter().map(Into::into).collect(),
            project,
            extra: previous.extra.clone(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpaceStatus {
    pub description: SpaceDescription,
    pub source: DescriptionSource,
    pub problems: Vec<String>,
    pub revision: Option<String>,
}

impl From<core::SpaceState> for SpaceStatus {
    fn from(state: core::SpaceState) -> Self {
        Self {
            description: state.description.as_ref().into(),
            source: state.source.into(),
            problems: state.problems,
            revision: state.revision,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TypeCount {
    pub object_type: ObjectType,
    pub count: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FieldDraft {
    pub label: String,
    pub kind: FieldKind,
    #[uniffi(default = [])]
    pub choices: Vec<String>,
    #[uniffi(default = None)]
    pub default_choice: Option<String>,
}

impl From<FieldDraft> for core::FieldDraft {
    fn from(draft: FieldDraft) -> Self {
        Self {
            label: draft.label,
            kind: draft.kind.into(),
            choices: draft.choices,
            default_choice: draft.default_choice,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct FieldPatch {
    #[uniffi(default = None)]
    pub label: Option<String>,
    #[uniffi(default = None)]
    pub choices: Option<Vec<String>>,
    #[uniffi(default = None)]
    pub default_choice: Option<String>,
}

impl From<FieldPatch> for core::FieldPatch {
    fn from(patch: FieldPatch) -> Self {
        Self {
            label: patch.label,
            choices: patch.choices,
            default_choice: patch.default_choice,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TypeDraft {
    pub name: String,
    pub singular: String,
    #[uniffi(default = None)]
    pub icon: Option<String>,
    #[uniffi(default = None)]
    pub color: Option<TypeColor>,
    #[uniffi(default = None)]
    pub view: Option<TypeView>,
    #[uniffi(default = [])]
    pub fields: Vec<FieldDraft>,
}

impl From<TypeDraft> for core::TypeDraft {
    fn from(draft: TypeDraft) -> Self {
        Self {
            name: draft.name,
            singular: draft.singular,
            icon: draft.icon,
            color: draft.color.map(Into::into),
            view: draft.view.map(Into::into),
            fields: draft.fields.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct TypePatch {
    #[uniffi(default = None)]
    pub name: Option<String>,
    #[uniffi(default = None)]
    pub singular: Option<String>,
    #[uniffi(default = None)]
    pub icon: Option<String>,
    #[uniffi(default = None)]
    pub color: Option<TypeColor>,
    #[uniffi(default = None)]
    pub view: Option<TypeView>,
    #[uniffi(default = None)]
    pub group_by: Option<String>,
    #[uniffi(default = None)]
    pub hidden: Option<bool>,
}

impl From<TypePatch> for core::TypePatch {
    fn from(patch: TypePatch) -> Self {
        Self {
            name: patch.name,
            singular: patch.singular,
            icon: patch.icon,
            color: patch.color.map(Into::into),
            view: patch.view.map(Into::into),
            group_by: patch.group_by,
            hidden: patch.hidden,
        }
    }
}

#[uniffi::export]
pub fn preset_space_description(preset: SpacePreset, language: Language) -> SpaceDescription {
    (&core::SpaceDescription::preset(preset.into(), language.into())).into()
}

#[uniffi::export]
pub fn humanized_field_name(name: String) -> String {
    core::schema::humanize(&name)
}

#[uniffi::export]
impl Workspace {
    #[uniffi::constructor]
    pub fn create(
        path: String,
        preset: SpacePreset,
        language: Language,
        seeds_starter_data: bool,
        project_root: Option<String>,
    ) -> PlecOutcome<Arc<Self>> {
        let setup = core::SpaceSetup {
            seeds_starter_data,
            project_root: project_root
                .map(|root| root.trim().to_owned())
                .filter(|root| !root.is_empty())
                .map(PathBuf::from),
        };
        let inner = core::Workspace::create_space(path, preset.into(), language.into(), &setup)?;
        Ok(Self::wrapping(inner))
    }

    pub fn space(&self) -> SpaceStatus {
        self.core().space().into()
    }

    pub fn type_definitions(&self) -> Vec<TypeDefinition> {
        self.core()
            .type_definitions()
            .iter()
            .map(Into::into)
            .collect()
    }

    pub fn type_definition(&self, object_type: ObjectType) -> Option<TypeDefinition> {
        self.core()
            .type_definition(&object_type)
            .as_ref()
            .map(Into::into)
    }

    pub fn type_counts(&self) -> PlecOutcome<Vec<TypeCount>> {
        Ok(self
            .core()
            .type_counts()?
            .into_iter()
            .map(|count| TypeCount {
                object_type: count.object_type,
                count: count.count,
            })
            .collect())
    }

    pub fn reload_space(&self) -> PlecOutcome<SpaceStatus> {
        Ok(self.core().reload_space()?.into())
    }

    pub fn replace_space(
        &self,
        description: SpaceDescription,
        expected_revision: Option<String>,
    ) -> PlecOutcome<SpaceStatus> {
        let previous = self.core().space_description();
        let converted = description.into_core(&previous);
        Ok(self
            .core()
            .replace_space(converted, expected_revision.as_deref())?
            .into())
    }

    pub fn add_type(&self, draft: TypeDraft) -> PlecOutcome<TypeDefinition> {
        Ok((&self.core().add_type(draft.into())?).into())
    }

    pub fn update_type(
        &self,
        object_type: ObjectType,
        patch: TypePatch,
    ) -> PlecOutcome<TypeDefinition> {
        Ok((&self.core().update_type(&object_type, patch.into())?).into())
    }

    pub fn move_type(&self, object_type: ObjectType, position: u32) -> PlecOutcome<SpaceStatus> {
        Ok(self.core().move_type(&object_type, position)?.into())
    }

    pub fn remove_type(&self, object_type: ObjectType) -> PlecOutcome<SpaceStatus> {
        Ok(self.core().remove_type(&object_type)?.into())
    }

    pub fn add_field(
        &self,
        object_type: ObjectType,
        draft: FieldDraft,
    ) -> PlecOutcome<FieldDefinition> {
        Ok((&self.core().add_field(&object_type, draft.into())?).into())
    }

    pub fn update_field(
        &self,
        object_type: ObjectType,
        name: String,
        patch: FieldPatch,
    ) -> PlecOutcome<FieldDefinition> {
        Ok((&self
            .core()
            .update_field(&object_type, &name, patch.into())?)
            .into())
    }

    pub fn remove_field(&self, object_type: ObjectType, name: String) -> PlecOutcome<SpaceStatus> {
        Ok(self.core().remove_field(&object_type, &name)?.into())
    }

    pub fn set_project_root(&self, path: Option<String>) -> PlecOutcome<SpaceStatus> {
        Ok(self.core().set_project_root(path.as_deref())?.into())
    }
}
