# Architecture

Plec is a small Rust core with thin shells around it. The core owns every rule about the data. The macOS app and the MCP server call it and add nothing of their own, which is what lets a second native interface be built without touching the logic.

```
┌────────────────────┐   ┌────────────────────┐   ┌──────────────────────┐
│  Plec.app (Swift)  │   │  plec-mcp (Rust)   │   │  Obsidian, editors,  │
│  SwiftUI + AppKit  │   │  MCP over stdio    │   │  git, sync clients   │
└─────────┬──────────┘   └─────────┬──────────┘   └──────────┬───────────┘
          │ UniFFI                 │ direct                  │ files
┌─────────▼──────────┐             │                         │
│  plec-ffi (Rust)   │             │                         │
└─────────┬──────────┘             │                         │
          │                        │                         │
┌─────────▼────────────────────────▼──────────┐              │
│              plec-core (Rust)               │              │
│  format · index · search · links · boards   │              │
└─────────┬───────────────────────────────────┘              │
          │ reads and writes                                 │
┌─────────▼──────────────────────────────────────────────────▼───────────┐
│  Vault folder: Markdown files, JSON Canvas files, .plec/index.sqlite   │
└────────────────────────────────────────────────────────────────────────┘
```

## Principles

- **Files are the source of truth.** Objects are Markdown with YAML frontmatter and boards are JSON Canvas. The SQLite index is a cache that is rebuilt from the files. See [DATA_FORMAT.md](DATA_FORMAT.md).
- **Local-first.** No account, no cloud, no telemetry. The network is used only for arXiv and for the update check.
- **No AI inside.** Claude and other clients connect from outside through MCP. See [MCP.md](MCP.md).
- **Logic lives in the core.** Anything both the app and the server need is written once, in Rust, with tests that run on macOS, Windows and Linux.
- **No comments in code.** Names carry the meaning and explanations live in this folder. See [CONTRIBUTING.md](../CONTRIBUTING.md).

## Repository

| Path | Role |
|---|---|
| `crates/plec-core` | The library everything else is built on |
| `crates/plec-mcp` | MCP server executable |
| `crates/plec-ffi` | UniFFI layer that exposes the core to Swift and C# |
| `crates/plec-sync` | Team sync client: shared documents, the file bridge and the live session |
| `crates/uniffi-bindgen` | Generates the bindings, so no global tool is needed |
| `apps/macos` | The macOS app |
| `apps/windows` | Placeholder with a pointer to the plan in [WINDOWS.md](WINDOWS.md) |
| `xtask` | Repository automation, currently the no-comments check |
| `scripts` | Build and test entry points |

## plec-core

| Module | Responsibility |
|---|---|
| `model`, `schema` | Type ids, relations, field values, field kinds, and the fields of the four built-in types. A type id is a string; `paper`, `concept`, `idea` and `direction` are constants, and behaviour that belongs to one of them (paper import, the PDF reader, `directions`, the pipeline stage) is keyed by its `BuiltinKind`. |
| `space` | The space description: reading and checking `space.yaml`, writing it back with unknown keys kept, the Research, Project and Blank presets, and classifying a path by the folder of its type. Without `space.yaml` the description is the Research one. |
| `frontmatter` | Splitting a file into YAML and body, lenient reading, canonical writing that keeps unknown keys. |
| `vault` | Folder layout, file names from titles, atomic writes, content revisions, scanning. |
| `links` | Finding `[[wikilinks]]` with a real Markdown parser, rewriting them on rename, plain-text previews. |
| `index` | SQLite schema, full-text search (FTS5), lists with filters and sorting, name resolution, backlinks, tags, boards. |
| `board` | The JSON Canvas model, validation, free-slot placement inside sections, arrows, moving sections with their cards. |
| `seed` | Starter data in English and Russian. |
| `arxiv` | Parsing links and identifiers, reading the arXiv Atom feed, downloading PDF files. |
| `doi` | Parsing DOIs and DOI links, reading citation metadata from doi.org. |
| `bibtex` | Reading BibTeX with macros, braces and LaTeX accents, writing papers back as BibTeX, plain citations. |
| `export` | One self-contained HTML page for a whole space, with boards drawn as SVG. |
| `activity` | The journal of changes made through an agent: what changed, by whom, and the file contents before and after, so a change can be undone exactly. |
| `watch` | File watching with batching. |
| `workspace` | The facade. Opens a vault, loads its description, and exposes every operation, including reading and changing the tabs. |
| `settings` | Location of the chosen vault, shared by the app and the server. |
| `agents` | Where each supported agent keeps its MCP settings and in which format, planning a change as a diff, applying it with a backup. |
| `update` | Asking GitHub for the latest release, comparing versions, downloading the package and verifying its checksum. |
| `changelog` | Reading `CHANGELOG.md` into releases and sections. The What's New window, the update sheet and the release workflow all use it. |

### Workspace

`Workspace` is what callers hold. It keeps one mutex around the index, the loaded space description and an in-memory map of every file it has seen, with its revision. All operations go through that lock, so a multi-step change such as a rename can not interleave with a reindex.

Folder lookup, field validation, the index, export, the activity journal, trash and sync all ask the loaded description which folder belongs to which type and which fields a type has. When `space.yaml` changes, by hand, through the app or through sync, the workspace reloads it under the lock. When types, folders or fields changed, it creates the folders of new types and rebuilds the index from the files; a renamed, hidden or moved tab needs no rebuild. A `space.yaml` with a mistake leaves the last valid description, cached in `.plec/space.cache.yaml`, in place and is reported instead.

A write goes like this:

1. Read the current file and compare its revision with the one the caller expects.
2. Apply the change in memory.
3. Write the file atomically.
4. Update the index and the in-memory map.
5. Release the lock and notify observers.

Reads that return a whole object go to the file, not to the index. This keeps optimistic locking correct even when the index is momentarily behind.

### Keeping several processes in step

The app, the MCP server and any other program may write to the vault at the same time.

- Every Plec process watches the vault folder. File events are batched for about a tenth of a second and then reconciled: for each changed path the file is read, its revision is compared with what this process last saw, and only a real difference is indexed and reported.
- The comparison is made against the in-memory map and not against the shared index. Otherwise a change made by the server would already be in the index by the time the app looks, and the app would conclude that nothing happened.
- The index runs in write-ahead mode with a busy timeout, and every index update is idempotent, so two processes indexing the same file do no harm.
- Folder-level events, such as a folder being renamed or a branch being checked out, trigger a full reconcile, which compares file stamps and touches only what differs.

A change made through Claude shows up in the open window in well under a second without a restart. `crates/plec-core/tests/concurrency.rs` covers this with two workspaces on one folder.

### Identity

An object is found by its `id`, never by its path. Links in text are found by name. Renaming therefore has three effects, all handled in one operation: the file is renamed, links and `directions` lists that pointed to the old name are rewritten, and board cards are repointed.

Files created by other tools have no `id` yet. They are indexed under an identifier derived from their path and are left untouched until Plec needs to write to them or refer to them, at which point the frontmatter is added.

### Performance

With 10 000 objects on an Apple silicon laptop, a cold index takes about 1.3 seconds, reopening takes about 20 milliseconds, and searches and list pages return in a few milliseconds. `crates/plec-core/tests/performance.rs` enforces a budget of 10 seconds and 100 milliseconds in release mode.

## plec-mcp

A thin adapter built on the official Rust MCP SDK. Each tool parses its arguments, runs one core call on a blocking thread and renders the result as compact JSON. Core errors become tool errors with a stable `code`. The server holds a `Workspace` with its own watcher, so it sees edits made by the app or by other programs while a session is open.

Type ids in the tool schemas come from the space description: every time the tools are listed, the schemas are filled with the ids and fields of the current space, and the server sends `notifications/tools/list_changed` when `space.yaml` changes. A Research space gets the same instructions and schemas as before.

## plec-ffi

The core is exposed to native interfaces through [UniFFI](https://mozilla.github.io/uniffi-rs/) with procedural macros, without an interface definition file.

- The API is one object, `Workspace`, plus records, enums and a few free functions. It contains nothing specific to Swift, so C# bindings can be generated from the same crate.
- Calls are synchronous. The interface runs them off its main thread.
- Change notifications arrive through one foreign-implemented trait, `VaultObserver`, called from a background thread.
- Boards cross the boundary as plain lists of nodes and edges. On save the layer merges them into the existing file so that keys written by other applications survive.
- `ObjectType` is a custom type over a string. In Swift it is `struct ObjectType: Hashable, Sendable { let id: String }` with `.paper`, `.concept`, `.idea` and `.direction` as static members, defined in `apps/macos/Sources/PlecCore` and wired up in `crates/plec-ffi/uniffi.toml`.
- UniFFI is pinned to the newest version that the C# generator supports.

## plec-sync

The client side of team mode, described for users in [TEAM.md](TEAM.md). The server it talks to is a separate service run by Plec.

- Every object, every board and the space itself (the list of objects and boards with their paths) is a [Yjs](https://yjs.dev) document, kept through [Yrs](https://github.com/y-crdt/y-crdt). Edits from several people merge without conflicts.
- The text of `space.yaml` lives in the space document under its own key, `space_yaml` in the `meta` map, and is replaced as a whole, never merged. A remote change rewrites the file and reloads the description before any object is placed; a local change replaces the key. Objects in the folders of custom types sync like the built-in ones. Fields that version 0.5.0 does not know, the added fields of built-in types and all fields of custom types, are stored with the unknown frontmatter keys of the object document, so older clients keep them. Older clients skip entries whose folders they do not know and ignore the new key.
- The files stay the source of truth. The bridge turns a changed file into a document update by diffing it against the document, and writes a merged document back to its file. Files edited while the app was closed are diffed in the same way when the session starts.
- State lives in `.plec/sync/` inside the space: `link.json` says which shared space and account the folder belongs to, `docs/` holds the documents, `pending.log` keeps updates that have not reached the server, and `cursor.json` records how far the folder has caught up. A folder without `link.json` never starts a session.
- The session runs on background threads over one WebSocket connection. It sends local updates, applies remote ones, shares presence, reconnects with backoff, and falls back to fetching whole documents when it is too far behind.
- `plec-ffi` exposes it as `SyncAccount` (sign-in and tokens), `SyncSpaces` (share, join, list) and `SyncSession`. The app keeps tokens in the Keychain and passes them in through a foreign-implemented trait.

## macOS app

SwiftUI, with AppKit where SwiftUI is not enough: the canvas and the Markdown editor.

| Folder | Contents |
|---|---|
| `App` | Scenes, menu commands, the root model |
| `Core` | Access to the Rust core, change relay, drag payload |
| `Sidebar`, `List`, `Detail` | The three columns |
| `Editor` | Markdown editor with live rendering and link completion |
| `Canvas`, `Board` | The board canvas and the screen that hosts it |
| `QuickOpen`, `Import`, `Trash`, `Settings` | The remaining screens; `Import` also holds the queue that downloads arXiv PDFs two at a time |
| `Updates`, `WhatsNew`, `Onboarding` | Update check and installation, release notes, the welcome tour |
| `Home` | The home page of a space and the graph of connections |
| `Reader` | The PDF reader, in its own window and next to a paper's note: highlights written into the PDF, quotes sent to the open note |
| `Capture` | Quick capture: the global shortcut, the floating panel, the menu bar item, the inbox |
| `Activity` | The list of changes made by agents, with undo |
| `Export` | Saving a space as a web page, a PDF or BibTeX |
| `Theme`, `Shared` | Colors, metrics and small reusable views |

State lives in observable models on the main actor. `AppModel` owns the open vault and the navigation state. Each screen has a small model of its own that loads through `VaultClient`, which hops to a background task for every core call.

The core reports changes through `VaultChangeRelay`, which turns the callback into an async stream. `AppModel` consumes it on the main actor and bumps version counters, and views reload when the counter they depend on changes.

Editing is saved automatically. Field and body edits are debounced, the title is saved when editing ends because it renames the file. Every save carries the revision the editor last read. If another program changed the file in the meantime, the editor reloads when it has no unsaved edits and otherwise shows both choices to the user.

The generated Swift bindings are compiled into a separate static library target, `PlecCore`. This keeps the strict concurrency settings of the app from being applied to generated code.

### Build

`scripts/build-macos.sh` does everything:

1. builds `plec-ffi` and `plec-mcp` for arm64 and x86_64 and merges them with `lipo`;
2. generates the Swift bindings into `apps/macos/Generated`;
3. packs the static library and its header into `PlecFFI.xcframework`;
4. generates the Xcode project with XcodeGen and builds the app;
5. places the universal `plec-mcp` at `Plec.app/Contents/Helpers/plec-mcp` and copies the app to `dist/`.

Generated files are copied only when their content changed, so a change to Rust code that does not alter the API does not recompile Swift.

`scripts/test-macos.sh` runs the Swift tests. They include window snapshot tests that render the main screens in light and dark appearance.

### Spaces and the graph

A space is simply a vault folder. The list of known spaces and the current one are kept in the shared settings file, next to the chosen vault path, so the MCP server starts in the space the app is showing when it is launched without `--vault`. It does not follow later switches on its own: it names its space in every answer, warns when the app is showing another one, and moves only when the agent calls `switch_space`. There is no built-in default: the app begins by asking for a first space, and a new space starts empty unless the example research notes are requested.

The graph on the home page comes from one core call that returns every object with its degree and every connection: links in text, typed relations and direction membership. For large vaults it returns the most connected objects up to a limit. The local graph beside an object comes from a separate call that returns only that object, its neighbours and the connections between them, so it stays complete in a vault of any size. The layout is a force-directed simulation computed off the main thread and drawn with a SwiftUI canvas.

### Updates

The core asks the GitHub API for the latest release of the repository named in `Cargo.toml` and compares its tag with the running version. When a newer one exists, the app shows its notes, which are the matching section of `CHANGELOG.md`.

Installing downloads `Plec-macos-universal.zip`, checks it against `checksums.txt` from the same release, unpacks it, verifies bundle identifier, version and code signature, swaps the new bundle into the place of the running one and relaunches. If the app can not write to its own location, for instance while macOS runs it from a quarantine location, it offers the release page instead.

`CHANGELOG.md` and its Russian translation are bundled with the app. A core test keeps the two in the same shape.

## Tests

| Where | What |
|---|---|
| `plec-core` unit tests | Frontmatter round trips, link parsing, file naming, index queries, canvas operations, arXiv parsing, Claude Desktop configuration changes |
| `plec-core/tests/workspace.rs` | End-to-end behavior of the facade on a temporary vault, starter data, JSON Canvas validity |
| `plec-core/tests/concurrency.rs` | External edits, two processes on one vault, revision conflicts |
| `plec-core/tests/performance.rs` | Timing budgets on 10 000 objects |
| `plec-mcp/tests/stdio.rs` | A real server process driven over stdio through a full session |
| `plec-ffi/tests/api.rs` | The binding layer, including board merging |
| `apps/macos/Tests` | Interface logic and window snapshots |
| `xtask` | The comment scanner |
