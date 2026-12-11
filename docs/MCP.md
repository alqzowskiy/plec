# MCP server

`plec-mcp` exposes a Plec vault to Claude and to any other client of the [Model Context Protocol](https://modelcontextprotocol.io). It is the only integration Plec has. There is no AI inside the app.

- Transport: standard input and output, one JSON message per line.
- Server name: `plec`.
- Logs go to standard error. Standard output carries protocol messages only.

## Running it

```sh
plec-mcp
```

The server starts in the space that is open in the Plec app, and stops with a message if no space has been created yet.

```sh
plec-mcp --vault "/path/to/folder"
```

With `--vault` it starts in that folder instead. A completely empty folder passed this way is filled with the example research notes.

The macOS app ships the server at `Plec.app/Contents/Helpers/plec-mcp`.

## Connecting a client

In the app, open Settings and choose the Agents tab. It lists the agents Plec can connect on its own and shows whether each one is installed and connected. Press Connect next to one: the app shows the exact change to that agent's settings file, makes a backup, adds one entry and leaves everything else alone. Restart the agent afterwards.

| Agent | Settings file on macOS | Where the entry goes |
|---|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | `mcpServers.plec` |
| Claude Code | `~/.claude.json` | `mcpServers.plec` |
| Codex | `~/.codex/config.toml` | `[mcp_servers.plec]` |
| Gemini CLI | `~/.gemini/settings.json` | `mcpServers.plec` |
| Cursor | `~/.cursor/mcp.json` | `mcpServers.plec` |
| Visual Studio Code with GitHub Copilot | `~/Library/Application Support/Code/User/mcp.json` | `servers.plec` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` | `mcpServers.plec` |

A settings file that contains comments or is otherwise not plain JSON is never rewritten. Plec says so and you can paste the entry yourself: the copy button next to each agent puts the entry on the clipboard in that agent's format.

The entry does not name a space, so one connection serves all of them. An entry written by an earlier build that pins one folder with `--vault` is shown as needing an update.

To connect any other client by hand, add this entry to its configuration:

```json
{
  "mcpServers": {
    "plec": {
      "command": "/Applications/Plec.app/Contents/Helpers/plec-mcp",
      "args": []
    }
  }
}
```

Codex uses TOML instead:

```toml
[mcp_servers.plec]
command = "/Applications/Plec.app/Contents/Helpers/plec-mcp"
args = []
```

On Windows, Claude Desktop keeps its configuration in `%APPDATA%\Claude\claude_desktop_config.json` and Visual Studio Code in `%APPDATA%\Code\User\mcp.json`. The files under the home folder have the same names on every system.

## Spaces

The app keeps each project in its own space. The server works in one space at a time and never changes it behind the model's back:

- It starts in the space that is open in the app when the agent launches the server.
- Every answer, including errors, carries `space` with the name of the space the call ran in.
- When the app is showing a different space, the answer also carries `notice`, which says so and asks the model to tell the user. This is what happens after the user switches spaces in the app while an agent session is running.
- `list_spaces` shows the registered spaces, and `switch_space` moves the session to another one.

Ids and revisions belong to one space and mean nothing in another.

## Types of a space

A space describes its tabs in `space.yaml` (see [DATA_FORMAT.md](DATA_FORMAT.md#space-description)). Without that file it is a Research space with the types `paper`, `concept`, `idea` and `direction`. Every tool that takes or returns a type uses the type ids of the current space:

- The tool schemas list the type ids of the space in `enum`, and the description of `fields` in `create_object` lists the fields of each type. They are built from the description every time the tools are listed.
- When `space.yaml` changes, or `switch_space` moves to another space, the server sends `notifications/tools/list_changed`, so a client that listens lists the tools again.
- An id the space does not have is rejected with `invalid_argument`, and the message lists the ids it has.
- `describe_space` returns the types with their folders and fields.
- When `space.yaml` has a mistake, the space keeps its last valid description and every answer carries `space_problems`, a list of what is wrong.

The import tools, `import_arxiv`, `import_doi` and `import_bibtex`, only create papers. In a space without the `paper` type they fail with `invalid_argument`.

## What the server tells the model

The `instructions` sent at start describe the object types and their fields, the two starter boards, and the working rules. A space with a `space.yaml` gets instructions written from its description: its own types and fields, a pointer to `describe_space`, and only the rules that apply to the types it has.

- Do not write the body of a concept or an idea unless the user explicitly asks. Importing, fields, tags, relations and board layout are fine.
- `update_object` needs the revision from the latest read.
- Look for an existing object before creating one.
- Nothing is deleted permanently through MCP.
- If a `notice` says the app is showing another space, ask the user which one they mean before writing.

## Answers and errors

Every answer is one text item with compact JSON. Each one has `space`, `notice` when the app is showing a different space, and `space_problems` when `space.yaml` has a mistake; the examples below leave them out. Lists are paged and never return more than 100 entries. Paged answers carry `total`, `offset` and `has_more`.

A failed call returns `isError: true` and this shape:

```json
{"error":{"code":"revision_conflict","message":"revision conflict, current revision is 9f2c…","current_revision":"9f2c…"}}
```

| Code | Meaning |
|---|---|
| `not_found` | No object, board, section or board item matches. The message names what was looked for and, where it helps, what exists. |
| `invalid_argument` | A value is missing, malformed or not allowed. The message lists the allowed values. |
| `revision_conflict` | The file changed after it was read. `current_revision` holds the revision to retry with. |
| `network_error` | arXiv could not be reached. |
| `parse_error`, `io_error`, `index_error` | A file could not be read or written. |

## Tools

### Spaces

#### `list_spaces`

```json
{}
```

```json
{"spaces":[{"name":"Thesis","path":"/Users/you/Documents/Plec Spaces/Thesis","current":true,"shown_in_app":false,"available":true},{"name":"Side project","path":"/Users/you/Documents/Plec Spaces/Side project","current":false,"shown_in_app":true,"available":true}],"space":"Thesis","notice":"The Plec app is showing the space 'Side project', but you are working in 'Thesis'. Tell the user, and call switch_space if they want you to work in the other one."}
```

`current` marks the space this session works in, `shown_in_app` the one open in the app, and `available` is false when the folder is missing, for example on an unplugged disk.

#### `switch_space`

```json
{"space": "Side project"}
```

Takes the name from `list_spaces`, in any letter case, or the folder path. Returns the object counts of the new space. The session stays in the old space if the new one can not be opened.

```json
{"switched":true,"path":"/Users/you/Documents/Plec Spaces/Side project","counts":{"papers":12,"concepts":4,"ideas":3,"directions":7,"boards":2},"space":"Side project"}
```

#### `describe_space`

```json
{}
```

```json
{"preset":"project","source":"file","types":[{"id":"task","name":"Tasks","singular":"Task","folder":"Tasks","builtin":null,"icon":"checklist","color":"green","view":"kanban","group_by":"status","hidden":false,"count":3,"fields":[{"name":"status","label":"Status","kind":"choice","choices":["todo","doing","done"],"default":"todo","builtin":false},{"name":"due","label":"Due date","kind":"date","builtin":false}]}],"project":{"root":"../my-app"}}
```

Types come in tab order. `builtin` names the built-in kind of a type or is `null` for a type of the space's own. `name` and `singular` are the English names for built-in types that do not set their own. `group_by` is the choice field a kanban board groups by, `count` the number of objects. `source` says where the description comes from: `builtin` for a space without `space.yaml`, `file`, `cache` when `space.yaml` has a mistake and the last valid copy is used, or `fallback` when there is no valid copy either. Then `problems` lists what is wrong.

### Reading

#### `search`

Full-text search across titles, bodies, fields and tags. Word prefixes match.

```json
{"query": "mode collapse", "types": ["paper"], "limit": 20}
```

```json
{"count":1,"results":[{"id":"6f0c…","type":"paper","title":"Homogenization of creative writing","snippet":"…reduces the diversity of ideas…"}]}
```

#### `list_objects`

Filters: `type`, `direction` (title or id), `tag`, `status`, `stance`, and `filters`, an object of field names and values such as `{"status": "todo", "done": false}`, where a list value matches objects that carry every listed item. Sorting: `sort` is one of `title`, `year`, `created`, `updated`, `status`, `stance`, `directions`; `sort_field` sorts by any field of the type instead, with empty values last; `descending` reverses either. Paging: `limit` up to 100, default 50, and `offset`.

```json
{"type": "paper", "direction": "Mode Collapse", "status": "to_read", "sort": "year", "descending": true}
```

```json
{"total":1,"offset":0,"has_more":false,"items":[{"id":"6f0c…","type":"paper","title":"…","revision":"41ab…","updated":"2026-12-06T11:30:00Z","fields":{"year":2024,"stance":"unknown","status":"to_read"},"tags":["diversity"]}]}
```

Long text fields such as `abstract` are left out of list items.

#### `get_object`

```json
{"id": "6f0c…"}
```

Returns the whole object: `id`, `type`, `title`, `path`, `revision`, `created`, `updated`, `tags`, `fields`, `body`, `relations` with the title of each target, `links` found in the body with what they resolve to, `backlinks`, and `boards` the object is on.

#### `list_tags`

```json
{}
```

```json
{"total":2,"offset":0,"has_more":false,"tags":[{"tag":"diversity","count":3},{"tag":"survey","count":1}]}
```

### Writing objects

#### `create_object`

Creates one to twenty objects in order.

```json
{"objects": [
  {"type": "paper", "title": "Homogenization of creative writing",
   "fields": {"authors": ["Ada Lovelace"], "year": 2024, "directions": ["AI Homogenization"]},
   "tags": ["diversity"]},
  {"type": "concept", "title": "Output diversity"}
]}
```

```json
{"created":[{"id":"6f0c…","type":"paper","title":"Homogenization of creative writing","path":"Papers/Homogenization of creative writing.md","revision":"41ab…"},{"id":"b7d1…","type":"concept","title":"Output diversity","path":"Concepts/Output diversity.md","revision":"c0de…"}]}
```

If an object in the batch is rejected, the ones before it stay created and the answer adds `failed_index` and `error`.

Field values are text, an integer or a list of strings. A checkbox field also takes `true` and `false`, a number field takes fractions, and a date field takes `YYYY-MM-DD`. The field names of each built-in type are listed in [DATA_FORMAT.md](DATA_FORMAT.md), and `describe_space` lists the fields of every type of the space. Each value is checked against its field, and a field the type does not have is rejected. Papers, concepts and ideas are filed under directions with the `directions` list. A direction says what it covers in its body; `description` is still accepted for files written by earlier versions.

#### `import_arxiv`

```json
{"reference": "https://arxiv.org/abs/1706.03762"}
```

Accepts `arxiv.org/abs/…`, `arxiv.org/pdf/…` and bare identifiers, with or without a version. Fills title, authors, year, venue, url and abstract. Importing the same paper again returns the existing object with `"created": false`.

```json
{"created":true,"object":{"id":"…","type":"paper","title":"Attention Is All You Need","path":"Papers/Attention Is All You Need.md","revision":"…","fields":{"authors":["Ashish Vaswani","…"],"year":2017,"arxiv_id":"1706.03762","stance":"unknown","status":"to_read"},"tags":[]}}
```

The PDF is not downloaded unless you ask for it with `download_pdf`, which defaults to `false`. Every PDF is a separate download from arXiv, so leave it off when importing many papers and turn it on for the ones someone will read. The file goes to `Attachments/` and the paper's `pdf` field points to it. A paper whose PDF is already there is not downloaded again.

```json
{"reference": "1706.03762", "download_pdf": true}
```

```json
{"created":true,"object":{"id":"…","type":"paper","title":"Attention Is All You Need","fields":{"arxiv_id":"1706.03762","pdf":"Attachments/1706.03762.pdf","…":"…"},"…":"…"}}
```

If the download fails, the paper is still imported and the answer carries the reason in `pdf_error`, with the same `code` and `message` as any other error:

```json
{"created":true,"object":{"…":"…"},"pdf_error":{"code":"network_error","message":"network error: …"}}
```

#### `import_doi`

```json
{"reference": "https://doi.org/10.1145/3635636.3656204"}
```

Accepts a DOI, `doi:…` or a `doi.org` link, and also everything `import_arxiv` accepts. Metadata comes from doi.org, so it works for any registered DOI. Fills title, authors, year, venue, url, doi and, when the publisher provides it, the abstract. Answers in the same shape as `import_arxiv`, and a DOI that is already in the space returns the existing paper.

#### `import_bibtex`

```json
{"bibtex": "@article{lovelace1843, title = {Notes on the Analytical Engine}, author = {Lovelace, Ada}, year = {1843}}"}
```

```json
{"created":[{"id":"…","title":"Notes on the Analytical Engine"}],"existing":[],"failed":[]}
```

An entry is matched against existing papers by DOI, then by arXiv identifier, then by title, so importing the same library twice creates nothing new. Entries without a title end up in `failed` with their key and a reason.

#### `export_bibtex`

```json
{"ids": ["6f0c…"]}
```

```json
{"count":1,"bibtex":"@article{anderson2024homogenization,\n  title = {…},\n  author = {Anderson, Barrett R. and Kreminski, Max},\n  year = {2024},\n}\n"}
```

Without `ids` every paper in the space is exported, sorted by title.

#### `update_object`

Changes only what is passed. `expected_revision` is required. In `fields`, a key set to `null` clears that field. `tags` and `body` replace the whole value. A new `title` renames the file and rewrites links to it.

```json
{"id": "6f0c…", "expected_revision": "41ab…", "fields": {"stance": "supports", "venue": null}, "tags": ["diversity", "writing"]}
```

Returns the object without its body, with the new `revision`.

#### `trash_object` and `restore_object`

```json
{"id": "6f0c…"}
```

`trash_object` moves the file to the trash and `restore_object` brings it back with the same id. There is no permanent delete through MCP.

#### `link_objects` and `unlink_objects`

```json
{"source_id": "6f0c…", "target_id": "b7d1…", "relation": "supports"}
```

Relations: `relates_to`, `supports`, `contradicts`, `builds_on`, `part_of`. The relation is stored in the source object. `unlink_objects` without `relation` removes every relation between the two. Both return the relations of the source and its new revision.

### Boards

A board is addressed by name (`Pipeline`) or by path (`Boards/Pipeline.canvas`).

#### `list_boards`

```json
{"total":2,"offset":0,"has_more":false,"boards":[{"name":"Hypothesis","path":"Boards/Hypothesis.canvas","object_cards":1},{"name":"Pipeline","path":"Boards/Pipeline.canvas","object_cards":0}]}
```

#### `get_board`

```json
{"board": "Pipeline"}
```

```json
{"name":"Pipeline","path":"Boards/Pipeline.canvas","revision":"…","sections":[{"id":"f8ac…","label":"Diagnosis","stage":"diagnose","x":0,"y":0,"width":380,"height":640}],"items":[{"id":"9a41…","kind":"object","x":24,"y":24,"width":300,"height":130,"section":"f8ac…","object":{"id":"6f0c…","type":"paper","title":"…"}}],"edges":[{"id":"e01f…","from":"f8ac…","to":"210d…"}],"total_items":1,"total_edges":4,"offset":0,"has_more":false}
```

Item kinds: `object`, `text`, `link` and `file`. An object card whose file is gone has `"missing": true`. `limit` and `offset` page items and edges together.

#### `create_board`

```json
{"name": "Reading plan", "sections": ["Now", "Later"]}
```

#### `add_to_board`

Pass either `object_id` or `text`. With `section`, the server finds a free spot inside that section and grows the section when it is full. A section is named by its label, its id or its pipeline stage key, in English or Russian. With `x` and `y`, the card goes exactly there. With neither, it goes below everything else.

```json
{"board": "Pipeline", "object_id": "6f0c…", "section": "Диагностика"}
```

```json
{"board":"Boards/Pipeline.canvas","revision":"…","item":{"id":"9a41…","kind":"object","x":24,"y":24,"width":300,"height":130,"section":"f8ac…","object":{"id":"6f0c…","type":"paper","title":"…"}}}
```

Adding an object that is already on the board moves its card and does not create a second one.

#### `connect_on_board`

```json
{"board": "Pipeline", "from": "6f0c…", "to": "9c33…", "label": "extends"}
```

`from` and `to` take a board item id, an object id or a section label.

#### `move_board_items`

```json
{"board": "Pipeline", "moves": [{"id": "9a41…", "x": 400, "y": 80}, {"id": "f8ac…", "width": 500}]}
```

Up to 100 moves per call. Moving a section carries the cards inside it.

#### `remove_from_board`

```json
{"board": "Pipeline", "items": ["9a41…"]}
```

Takes cards, notes, sections or arrows off the board. Arrows attached to a removed item go with it. The objects stay in the vault.

## Prompts

The server also offers ready-made requests through the prompts part of the protocol. Clients that support it show them in their own menu, for example after typing `/` in Claude Desktop.

| Prompt | Arguments | What it asks for |
|---|---|---|
| `weekly_review` | none | What changed this week, what is waiting to be read, three next steps. Read-only. |
| `challenge_hypothesis` | none | The strongest evidence against the main hypothesis and the gaps in its support. |
| `import_reading_list` | `references`, optional `direction` | Import a list of arXiv references and DOIs and file them as `to_read`. |
| `triage_inbox` | none | Go through items tagged `inbox` and propose where each belongs. |
| `fill_paper_fields` | `paper` | Propose method, metric, stance and directions from the abstract. |
| `arrange_pipeline` | none | Put ideas on the Pipeline board by their stage. |
| `find_connections` | optional `topic` | Find objects that belong together but are not linked. |
| `literature_table` | `direction` | A comparison table of the papers in one direction. Read-only. |

Every prompt repeats the working rules: name the space, do not write the body of a concept or an idea, and ask before changing anything unless the step says otherwise.

## The activity journal

Every change made through the server is recorded in the space under `.plec/activity/`: what was done, the name the client gave when it connected, and the contents of the touched files before and after. The app shows this under Agent Activity and can undo one change or a whole session. An undo puts the files back exactly, including links that a rename rewrote in other files, and is refused when a file has changed again since.

Nothing is recorded for changes the user makes in the app.

## Trying it from a terminal

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"terminal","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_boards","arguments":{}}}' \
  | plec-mcp --vault /tmp/plec-demo
```
