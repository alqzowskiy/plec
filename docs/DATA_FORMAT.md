# Vault data format

A Plec vault is an ordinary folder. Every object is a Markdown file, every board is a JSON Canvas file, and nothing else is required to read your data. The folder opens in Obsidian as is, and it can live in iCloud Drive, Dropbox or a git repository.

This document is the specification of that folder. The reference implementation is `crates/plec-core`.

## Layout

```
Plec/
├── Papers/        *.md
├── Concepts/      *.md
├── Ideas/         *.md
├── Directions/    *.md
├── Boards/        *.canvas
├── Attachments/   PDF files, images and other attachments
└── .plec/
    ├── config.json
    ├── index.sqlite
    ├── activity/
    ├── backups/
    └── trash/
```

A vault can be any folder. The app creates new ones under `~/Documents/Plec Spaces` on macOS and `%USERPROFILE%\Documents\Plec Spaces` on Windows. If only the `Plura Spaces` folder made by an earlier version exists there, new spaces keep going into it.

Subfolders inside the four object folders are allowed. The type of a file without a `type` key comes from its top-level folder. Files and folders whose name starts with a dot are ignored.

You can have several vaults. The app calls them spaces and lets you switch between them; each one is an independent folder with this layout, and nothing is shared between them.

Everything under `.plec/` is owned by Plec. `index.sqlite` is a cache that can be deleted at any time and is rebuilt from the files. `config.json` holds the format version. `activity/` is the journal of changes made by agents, with the earlier contents of the files they touched; deleting it only loses the ability to undo those changes. `backups/` keeps the original of a PDF from before Plec first wrote highlights into it, under the same relative path, for example `.plec/backups/Attachments/1706.03762.pdf`. Backups are never indexed or searched, and they can be deleted at any time. `sync/` exists only in a space shared through team mode and holds its sync state, described in [ARCHITECTURE.md](ARCHITECTURE.md#plec-sync); deleting it turns the folder back into an ordinary space.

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
| `type` | `paper`, `concept`, `idea` or `direction`. |
| `title` | Display title. May contain characters that are not allowed in file names. |
| `tags` | List of tags without the leading `#`. |
| `relations` | List of `{type, target_id}`. Types: `relates_to`, `supports`, `contradicts`, `builds_on`, `part_of`. |
| `created`, `updated` | RFC 3339 timestamps in UTC. `updated` changes when Plec writes the file. |

### Keys by type

| Type | Keys |
|---|---|
| paper | `authors` (list), `year` (integer), `venue`, `url`, `arxiv_id`, `doi`, `abstract`, `pdf` (path relative to the vault), `directions` (list of direction titles), `method`, `metric`, `stance` (`supports`, `contradicts`, `neutral`, `unknown`), `status` (`to_read`, `reading`, `read`) |
| concept | `aliases` (list), `directions` (list) |
| idea | `status` (`raw`, `developing`, `tested`, `dropped`), `directions` (list of direction titles), `pipeline_stage` (`diagnose`, `gaps`, `collect`, `train`, `measure`, optional; the app shows it only on ideas that already have one) |
| direction | `description` (written by earlier versions; new directions keep it in the body) |

A direction says what it covers in its Markdown body. Files from earlier versions may still carry a `description` key: the app shows it as the first paragraph of the text, and the first time you edit that text it moves the paragraph into the body and removes the key. Opening such a direction does not change the file.

Empty values are left out of the file. Choice keys with a default (`stance`, both `status` keys) are always written.

Plec writes keys in a fixed order: `id`, `type`, `title`, the type keys in the order above, `tags`, `relations`, `created`, `updated`, then every key it does not know. Unknown keys are preserved exactly, in their original order, so properties added by Obsidian or by plugins survive.

### Reading is lenient

Files are edited by people and by other tools, so reading accepts more than writing produces:

- a number where text is expected, and numeric text where an integer is expected;
- a single value where a list is expected;
- `tags` as a comma separated string, with or without `#`;
- an unknown choice value, which falls back to the default;
- Windows line endings and a byte order mark.

A file whose frontmatter is not valid YAML is skipped and left untouched.

### Files created elsewhere

A Markdown file dropped into an object folder by another tool shows up in Plec immediately, even without frontmatter. Its title is the file name, its type comes from the folder, and it gets a temporary identifier derived from its path.

Plec does not rewrite such a file on sight. The frontmatter is added the first time Plec itself changes the object or needs a stable identifier for it: when you edit it in Plec, link another object to it, put it on a board or move it to the trash.

A copy of an existing file carries the same `id` as the original. The copy is given its own identifier.

### File names

The file name is the title with only the problematic characters removed, so `Mode collapse: a survey` becomes `Mode collapse a survey.md`. This keeps `[[links]]` working in Obsidian, which resolves them by file name.

Removed characters: `\ / : * ? " < > |`, control characters, and `# ^ [ ]` because they break wikilinks. Whitespace is collapsed, leading and trailing dots and spaces are dropped, the name is limited to 120 characters, and names reserved on Windows get a trailing underscore. An empty result becomes `Untitled`. When a name is taken, ` 2`, ` 3` and so on are appended. The check ignores letter case.

Changing the title in Plec renames the file.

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

A new space is empty unless you ask for the example research notes when creating it. Opening an existing folder in the app never adds them, even when the folder is empty. The example consists of seven direction files, each describing itself in its text, the idea with the main hypothesis, and the boards `Pipeline` and `Hypothesis`. Texts and section labels follow the system language, English or Russian.

The MCP server adds the same example when it is pointed with `--vault` at a folder that is completely empty. A folder that already contains anything visible is never seeded.
