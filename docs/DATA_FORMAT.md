# Vault data format

A Plec vault is an ordinary folder. Every object is a Markdown file, every board is a JSON Canvas file, and nothing else is required to read your data. The folder opens in Obsidian as is, and it can live in iCloud Drive, Dropbox or a git repository.

This document is the specification of that folder. The reference implementation is `crates/plec-core`.

## Layout

```
Plec/
├── space.yaml     optional, see "Space description" below
├── Papers/        *.md
├── Concepts/      *.md
├── Ideas/         *.md
├── Directions/    *.md
├── Boards/        *.canvas
├── Attachments/   PDF files, images and other attachments
└── .plec/
    ├── config.json
    ├── index.sqlite
    ├── space.cache.yaml
    ├── activity/
    ├── backups/
    └── trash/
```

This is the layout of a Research space, the default. A space with a `space.yaml` has one folder per type it describes instead, for example `Overview/`, `Modules/`, `Decisions/`, `Terms/` and `Tasks/` in a Project space. `Boards/` and `Attachments/` are always there.

A vault can be any folder. The app creates new ones under `~/Documents/Plec Spaces` on macOS and `%USERPROFILE%\Documents\Plec Spaces` on Windows. If only the `Plura Spaces` folder made by an earlier version exists there, new spaces keep going into it.

Subfolders inside the object folders are allowed. The type of a file without a `type` key comes from its top-level folder. Files and folders whose name starts with a dot are ignored.

You can have several vaults. The app calls them spaces and lets you switch between them; each one is an independent folder with this layout, and nothing is shared between them.

Everything under `.plec/` is owned by Plec. `index.sqlite` is a cache that can be deleted at any time and is rebuilt from the files. `config.json` holds the format version. `activity/` is the journal of changes made by agents, with the earlier contents of the files they touched; deleting it only loses the ability to undo those changes. `backups/` keeps the original of a PDF from before Plec first wrote highlights into it, under the same relative path, for example `.plec/backups/Attachments/1706.03762.pdf`. Backups are never indexed or searched, and they can be deleted at any time. `sync/` exists only in a space shared through team mode and holds its sync state, described in [ARCHITECTURE.md](ARCHITECTURE.md#plec-sync); deleting it turns the folder back into an ordinary space. `space.cache.yaml` is a copy of the last valid `space.yaml`, used when the file has a mistake; it exists only in spaces that have a `space.yaml`.

Versions before 0.3.0, when the app was called Plura, kept this folder as `.plura/`. The first time Plec opens such a vault, it renames `.plura/` to `.plec/`, so the index, the trash and the activity journal carry over, and changes recorded before the rename can still be undone. If both folders exist, `.plec/` is used and `.plura/` is left as it is.

## Objects

An object is a Markdown file with YAML frontmatter:

```markdown
---
id: 0b0f3a52-5a43-4a43-9d0c-6f1f8f1d2a11
type: paper
title: 'Mode collapse: a survey'
authors:
- Ada Lovelace
year: 2023
directions:
- Mode Collapse
stance: supports
status: reading
tags:
- diversity
relations:
- type: builds_on
  target_id: 6d1c8b9e-0f55-4f0a-8a51-0a7f4b2f9c00
created: 2026-12-06T10:00:00Z
updated: 2026-12-06T11:30:00Z
---

Free Markdown written by you. See [[Entropy]].
```

### Common keys

| Key | Meaning |
|---|---|
| `id` | Stable identifier, a UUID. Relations and board cards point to it, so renaming a file never breaks them. |
| `type` | The type id: `paper`, `concept`, `idea`, `direction`, or a type id from `space.yaml`. |
| `title` | Display title. May contain characters that are not allowed in file names. |
| `tags` | List of tags without the leading `#`. |
| `relations` | List of `{type, target_id}`. Types: `relates_to`, `supports`, `contradicts`, `builds_on`, `part_of`. |
| `created`, `updated` | RFC 3339 timestamps in UTC. `updated` changes when Plec writes the file. |

### Keys by type

These are the built-in types. A space can give them extra fields and add types of its own in `space.yaml`, see below.

| Type | Keys |
|---|---|
| paper | `authors` (list), `year` (integer), `venue`, `url`, `arxiv_id`, `doi`, `abstract`, `pdf` (path relative to the vault), `directions` (list of direction titles), `method`, `metric`, `stance` (`supports`, `contradicts`, `neutral`, `unknown`), `status` (`to_read`, `reading`, `read`) |
| concept | `aliases` (list), `directions` (list) |
| idea | `status` (`raw`, `developing`, `tested`, `dropped`), `directions` (list of direction titles), `pipeline_stage` (`diagnose`, `gaps`, `collect`, `train`, `measure`, optional; the app shows it only on ideas that already have one) |
| direction | `description` (written by earlier versions; new directions keep it in the body) |

A direction says what it covers in its Markdown body. Files from earlier versions may still carry a `description` key: the app shows it as the first paragraph of the text, and the first time you edit that text it moves the paragraph into the body and removes the key. Opening such a direction does not change the file.

Empty values are left out of the file. Choice keys with a default (`stance`, both `status` keys) are always written.

Plec writes keys in a fixed order: `id`, `type`, `title`, the type keys in the order above followed by the fields the space adds in the order of `space.yaml`, `tags`, `relations`, `created`, `updated`, then every key it does not know. Unknown keys are preserved exactly, in their original order, so properties added by Obsidian or by plugins survive. A field removed from `space.yaml` becomes such an unknown key: its values stay in the files.

### Reading is lenient

Files are edited by people and by other tools, so reading accepts more than writing produces:

- a number where text is expected, and numeric text where an integer or a number is expected;
- a single value where a list is expected;
- `tags` as a comma separated string, with or without `#`;
- an unknown choice value, which falls back to the default;
- `yes`, `no`, `true`, `false`, `on`, `off`, `1` and `0` for a checkbox;
- a date with a time part, such as `2026-12-11T09:30:00Z`, which keeps only the date;
- Windows line endings and a byte order mark.

A file whose frontmatter is not valid YAML is skipped and left untouched.

### Files created elsewhere

A Markdown file dropped into an object folder by another tool shows up in Plec immediately, even without frontmatter. Its title is the file name, its type comes from the folder, and it gets a temporary identifier derived from its path. A file whose `type` names a type the space does not have is read with the type of its folder.

Plec does not rewrite such a file on sight. The frontmatter is added the first time Plec itself changes the object or needs a stable identifier for it: when you edit it in Plec, link another object to it, put it on a board or move it to the trash.

A copy of an existing file carries the same `id` as the original. The copy is given its own identifier.

### File names

The file name is the title with only the problematic characters removed, so `Mode collapse: a survey` becomes `Mode collapse a survey.md`. This keeps `[[links]]` working in Obsidian, which resolves them by file name.

Removed characters: `\ / : * ? " < > |`, control characters, and `# ^ [ ]` because they break wikilinks. Whitespace is collapsed, leading and trailing dots and spaces are dropped, the name is limited to 120 characters, and names reserved on Windows get a trailing underscore. An empty result becomes `Untitled`. When a name is taken, ` 2`, ` 3` and so on are appended. The check ignores letter case.

Changing the title in Plec renames the file.

## Space description

`space.yaml` in the root of the vault describes the tabs of the space: its object types, their fields, icon, color and default view. The file is optional. Without it the space is a Research space with the four built-in types above, and Plec never writes `space.yaml` into such a space unless you change its tabs or create the space from another preset.

```yaml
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
```

The order of `types` is the order of the tabs.

### Types

| Key | Meaning |
|---|---|
| `id` | Lowercase letters, digits and underscores, starting with a letter. Unique. It is the value of `type` in the files of this type. |
| `builtin` | `paper`, `concept`, `idea` or `direction` for a built-in type. It must match the id and can be left out, since those four ids are always built in. |
| `name`, `singular` | Tab name and the name of one object, for example `Tasks` and `Task`. Required for a custom type. A built-in type keeps its translated names unless they are given. |
| `folder` | Folder of the type's files, a single folder name. Required for a custom type. Two types cannot share a folder. `Boards` and `Attachments` are taken, and so are `Papers`, `Concepts`, `Ideas` and `Directions`, which always belong to the built-in types, even in a space that does not use them, so that clients from before 0.6.0 never mistake a custom type for a built-in one. |
| `icon` | An SF Symbol name. The app shows `doc.text` for a name it does not know. |
| `color` | `blue`, `green`, `orange`, `purple`, `pink`, `red`, `yellow`, `teal`, `gray` or `brown`. Anything else becomes the default: gray, or the usual color of a built-in type. |
| `view` | `list` (default), `table` or `kanban`. |
| `group_by` | The choice field whose values become the kanban columns. Defaults to the first choice field; without one there is no kanban. |
| `hidden` | `true` hides the tab from the sidebar and the lists. The files stay where they are. |
| `fields` | The fields of the type, below. A built-in type always has its built-in fields; `fields` can only add more, and a built-in field cannot be listed again. |

Keys Plec does not know are kept when Plec rewrites the file.

### Fields

| Key | Meaning |
|---|---|
| `name` | The frontmatter key, lowercase letters, digits and underscores, starting with a letter. `id`, `type`, `title`, `tags`, `relations`, `created` and `updated` are taken. |
| `label` | Text shown in the app. Without it the app shows the name with underscores as spaces, so `due_date` becomes "Due date". |
| `kind` | One of the kinds below. |
| `choices`, `default` | For a `choice` field: the allowed values, written in lowercase, and the optional value a new object starts with. |

| Kind | Written as |
|---|---|
| `text` | A string on one line. |
| `long_text` | A string that may span lines. |
| `integer` | A whole number. |
| `number` | A number, written without `.0` when it is whole. |
| `list` | A list of strings. |
| `choice` | One of the `choices`. |
| `date` | `YYYY-MM-DD`, for example `2026-12-31`. |
| `checkbox` | `true` or `false`. |
| `url` | A link as a string. |

### Presets

A new space starts from a preset. The names of the presets and of their tabs follow the language of the space, English or Russian, while folder names stay English so links and tools are predictable.

| Preset | Tabs |
|---|---|
| Research | The four built-in types. Nothing is written to `space.yaml`, and the example notes can be added. |
| Project | Memory about a code project. `overview` (Overview), `module` (Modules), `decision` (Decisions, `status`: `proposed`, `accepted` by default, `superseded`), `term` (Terms, `aliases` list) and `task` (Tasks, `status`: `todo` by default, `doing`, `done`, shown as a kanban board). Every type has `sources`, a list of paths relative to the code folder, and every type except `task` has `verified`, the commit the note was last checked against. `project.root` is the code folder, relative to the space folder when possible. |
| Blank | One tab, `note` (Notes), in `Notes/`. |

### Project memory

A space with a `project` section in `space.yaml` keeps the memory of a code project, which agents read and update over MCP (see [MCP.md](MCP.md#project-memory)). The Project preset writes this section.

```yaml
project:
  root: ../my-app
```

`root` is the code folder. Plec writes it relative to the space folder when that works, for example `../my-app`, and as an absolute path otherwise; both forms are read. A relative path uses `/` on every system. Choosing the folder in Settings, Spaces writes `root`. A `project` section without `root` is valid: the space is a project whose code folder is not chosen yet.

The memory lives in two fields, in every type that has both. In the Project preset these are `overview`, `module`, `decision` and `term`.

| Field | Meaning |
|---|---|
| `sources` | A list of paths relative to the code folder. A path names a file (`src/sync.rs`) or a folder (`src/sync` or `src/sync/`) and everything inside it. It can also be a simple glob: `*` and `?` match within one part of the path, `**` matches any number of parts, and a glob that matches a folder covers everything inside it, as in `src/**/*.rs` or `crates/*/Cargo.toml`. A path that leads out of the code folder is never followed. |
| `verified` | The commit the note was last checked against, as a hash. Plec writes the full hash; a shortened one is read too. |

Tasks have `sources` but no `verified`: they point at code without being a description of it, so they never go stale.

Every note with both fields is fresh, stale or unknown:

- With git, a note is stale when a file covered by its `sources` changed between the `verified` commit and the working tree. Committed changes always count. A change that is not committed yet, or a new file git does not ignore, counts when the file was modified after the note's `updated` time, so a note written after an edit is not stale because of that edit. A note that has `sources` but no `verified`, or whose `verified` commit the repository does not have, is stale as well.
- Without git, when the code folder is not a repository, a note is stale when a file covered by its `sources` was modified after the note's `updated` time, compared in whole seconds.
- A note is unknown when it has no `sources`, when the code folder is not set, cannot be found or is a file, when the repository has no commits yet, or when the folder is in a git repository but git is not installed or does not answer. None of these is an error.
- Otherwise the note is fresh.

Sources that match no file are reported as missing. That alone does not make a note stale. Plec only reads the repository, with `git status`, `git diff --name-only` and `git rev-parse`, and never changes it.

### Mistakes and changes

When `space.yaml` cannot be used, because it is not valid YAML, an id is repeated, a kind is unknown, a custom type has no folder or two types share a folder, the space opens with the last valid description, kept in `.plec/space.cache.yaml`, or as a Research space if there has never been one. The app and the MCP server report what is wrong. Plec never overwrites a `space.yaml` that has a mistake on its own.

The file is watched like every other file, so editing it by hand, or a teammate changing it, updates the open app and the MCP server right away. When the types change, the index is rebuilt from the files. Changes made in the app are written with a revision check, like objects: the revision of `space.yaml` is the SHA-256 of its content.

In a shared space, `space.yaml` travels with the space as a whole: the last change wins, it is never merged line by line.

## Links

`[[Target]]` in a body is a link. All of these forms work:

| Form | Meaning |
|---|---|
| `[[Entropy]]` | Link by name. |
| `[[Entropy\|shown text]]` | Link with different visible text. |
| `[[Entropy#Definition]]` | Link to a heading. Plec links to the object and keeps the heading. |
| `[[Concepts/Entropy]]` | Link with the folder, for names shared by several objects. |
| `![[Entropy]]` | Embed. Counted as a link. |

Links inside code spans and code blocks are ignored. Names are compared without regard to case and repeated whitespace.

A name resolves in this order: file name or path, then title, then alias. When several objects match equally well, one of them is picked consistently; use the folder form to say which one you mean. Links that resolve to nothing are kept and reported as unresolved.

Backlinks are computed by the index. An object lists three kinds of them: links from bodies, typed relations that point to it, and, for a direction, every object that names it in `directions`.

When an object is renamed, Plec rewrites the links that pointed to it, the `directions` lists that named it, and the board cards that showed it. Heading and visible text of each link are kept. If the new name is already used by another object, the rewritten links include the folder.

## Boards

Boards are [JSON Canvas 1.0](https://jsoncanvas.org) files in `Boards/`.

| Plec element | JSON Canvas node |
|---|---|
| Object card | `file` node whose `file` is the path of the `.md` file relative to the vault |
| Text note | `text` node |
| Section | `group` node with a `label` |
| Arrow | edge with an optional `label` |

A card belongs to a section when its center lies inside the section rectangle. Moving a section moves its cards.

### Extensions

Plec stores extra data in keys that start with `plec`. Other JSON Canvas applications ignore them, and Plec in turn preserves every key it does not know, on nodes, on edges and at the top level.

| Key | On | Meaning |
|---|---|---|
| `plecObjectId` | `file` nodes | The `id` of the object on the card. Lets a card survive a file rename made outside Plec. |
| `plecStage` | `group` nodes | Pipeline stage of a section: `diagnose`, `gaps`, `collect`, `train` or `measure`. Lets a section be found regardless of its label language. |

Boards written by versions before 0.3.0 name these keys `pluraObjectId` and `pluraStage`. Plec still reads them and writes the new names the next time it saves the board. If a node carries both names, the `plec` one is used.

Coordinates and sizes are integers, as the specification requires. Fractional values written by other tools are rounded when read.

## Trash

Deleting an object or a board moves its file to `.plec/trash/` under the same relative path, for example `.plec/trash/Papers/Mode collapse a survey.md`. Restoring moves it back. If the original name has been taken in the meantime, the restored file gets a numeric suffix. Emptying the trash deletes the files for good.

## Revisions and concurrent edits

The revision of an object or a board is the SHA-256 of the file content, written as 64 hexadecimal characters. A writer passes the revision it last read. If the file has changed since, the write is rejected with `revision_conflict` and the current revision, and nothing is written.

Files are written atomically: the content goes to a temporary file in the same folder, which then replaces the target.

The Plec app, the MCP server and any other editor may change the vault at the same time. Each Plec process watches the folder, re-reads changed files and notifies its user interface. The shared index is a SQLite database in write-ahead mode, so several processes can use it at once.

## Starter data

A new Research space is empty unless you ask for the example research notes when creating it. Spaces made from the other presets never get them. Opening an existing folder in the app never adds them, even when the folder is empty. The example consists of seven direction files, each describing itself in its text, the idea with the main hypothesis, and the boards `Pipeline` and `Hypothesis`. Texts and section labels follow the system language, English or Russian.

The MCP server adds the same example when it is pointed with `--vault` at a folder that is completely empty. A folder that already contains anything visible is never seeded.
