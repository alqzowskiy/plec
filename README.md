# Plec

<img src="docs/images/icon.png" width="96" alt="Plec icon">

Plec is an open-source workspace for research: papers, concepts, ideas and visual boards. It is built for the person doing the thinking. You collect what you read, write down what you understand, and lay it out until the connections show.

Your knowledge base is a folder of plain Markdown and [JSON Canvas](https://jsoncanvas.org) files on your disk. It opens in Obsidian as is. Working alone needs no account and no cloud, and there is no telemetry. The network is used only to import papers from arXiv and by DOI, for a daily check for a new release, and for team mode if you turn it on.

There is no AI inside the app. Plec ships an MCP server instead, so Claude or any other MCP client can do the mechanical work for you: import papers, fill in fields, arrange a board, search. The writing stays yours.

[Русская версия](README.ru.md)

![Plec main window](docs/images/main-window.png)

## What it does

- **Tabs that fit the work.** A space has its own tabs, each a kind of note with its fields, icon and color, described in a plain `space.yaml`. A new space starts from a preset: Research with papers, concepts, ideas and directions, Project, or Blank. Add, rename, reorder and hide tabs and their fields in Settings. Every note has tags and typed relations: relates to, supports, contradicts, builds on, part of.
- **List, table or kanban.** Show any tab as a list, as a table you sort and edit in place, or as a kanban with a column for each choice, where dragging a card changes its value.
- **Project memory.** A Project space keeps what an agent learns about a code project: an overview, modules, decisions, terms and tasks, each pointing to the source files it describes. The agent fills it over MCP and reads it back next time instead of reading the whole codebase again.
- **Links that work everywhere.** Type `[[` to link to anything. Backlinks appear on their own, and renaming an object rewrites the links that point to it.
- **Spaces.** Keep each project in its own space, a separate folder with its own objects and boards, and switch between them from the sidebar.
- **Team mode.** Share a space with your team and edit it together at the same time. Everyone keeps plain files on their own Mac, edits to the same note are merged, and the home page shows who is online. It is optional and free for now; see [docs/TEAM.md](docs/TEAM.md).
- **Home and graph.** Every space opens on a home page with its numbers, recent changes and a graph of how its objects connect, like the graph view in Obsidian.
- **Boards.** An infinite canvas with cards, text notes, sections and labeled arrows. Drag objects in from any list.
- **Paper import.** Paste an arXiv link or a DOI and get the title, authors, year and abstract. arXiv papers bring their PDF along, downloaded in the background. A BibTeX file brings in a whole library. Importing the same paper twice opens the one you have, and papers go back out as BibTeX or as a ready citation.
- **PDF reader.** A paper opens with its PDF right next to its note. Highlight in four colors and turn a highlight into a quote in the note with its page number, or attach a PDF of your own by dropping it in. Highlights are saved in the PDF itself, so Preview and other readers show them too. Before the first change Plec keeps a copy of the original file in the space.
- **Tables and images in notes.** Standard Markdown tables with Tab between cells, and images you paste or drop are saved inside the space.
- **Quick capture.** Press ⌥Space in any app, type a thought or paste a paper link, press Return and keep working. Captured items wait in the inbox on the home page.
- **Fast search.** Full-text search across everything, and quick open with ⌘K.
- **Works with your agent.** Connect Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code with Copilot or Windsurf from Settings in one click. Changes an agent makes appear in the open window right away, and the agent always says which space it is working in. Everything an agent changed is listed under Agent Activity, where one change or a whole session can be undone.
- **Export.** A whole space as one web page or a PDF, with its boards drawn.
- **Keeps itself current.** Plec checks GitHub for a new release once a day and installs it in one click. What changed is shown before you update and again in the What's New window. The check can be turned off.
- **Safe with other tools.** Edit the same folder in Obsidian, sync it with iCloud Drive or Dropbox, or keep it in git. Plec notices outside changes and never overwrites an edit it has not seen.

![Pipeline board](docs/images/board.png)

## Install

Plec runs on macOS 15 or newer, on Apple silicon and Intel. On macOS 26 and newer its panels use Liquid Glass; older systems get plain translucent panels.

1. Download `Plec-macos-universal.zip` from the [latest release](https://github.com/alqzowskiy/plec/releases/latest).
2. Unzip it and move `Plec.app` to Applications.
3. Open it and create your first space. A space is a folder for one project; new ones go to `~/Documents/Plec Spaces`. You can start empty or with example research notes.

Releases are signed with a Developer ID certificate and notarized by Apple, so macOS opens the app without a security warning.

## Connect an agent

1. In Plec, open Settings and choose the Agents tab.
2. Press Connect next to Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code or Windsurf. Plec shows the exact change to that agent's settings file, saves a backup and adds one entry.
3. Restart the agent.

Then ask it things like:

> Import these five arXiv papers and put them in the Diagnosis section of the Pipeline board.

> Which papers in my vault contradict the main hypothesis?

The server also brings ready-made requests, such as a weekly review, an inbox triage or a stress test of the main hypothesis. Clients that support prompts show them in their own menu.

For any other MCP client, use the copy button next to an agent and paste the entry into the client configuration. The server also runs on its own on Windows and Linux; binaries are attached to every release. All tools are described in [docs/MCP.md](docs/MCP.md).

## Your data

```
Plec/
├── Papers/        Markdown files
├── Concepts/
├── Ideas/
├── Directions/
├── Boards/        JSON Canvas files
├── Attachments/   PDF files and images
└── .plec/         index, trash, the agent activity journal and, in a shared space, sync state
```

Every object is a Markdown file with YAML frontmatter, named after its title. Boards are standard JSON Canvas 1.0 files. The whole format is specified in [docs/DATA_FORMAT.md](docs/DATA_FORMAT.md).

## Keyboard

| Shortcut | Action |
|---|---|
| ⌘K | Quick open and search |
| ⌘[ and ⌘] | Back and forward through what you opened |
| ⌘N | New object of the current type; on Home, asks what to create |
| ⇧⌘N | New board |
| ⇧⌘A | Import a paper |
| ⌥Space | Quick capture, from any app |
| ⌘1 to ⌘9 | The tabs of the space, in order |
| ⌘F | Filter the current list |
| ⌘⌫ | Move to trash; on a board, delete the selected cards |

## Build from source

You need Rust stable, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/alqzowskiy/plec.git
cd plec
scripts/build-macos.sh
open dist/Plec.app
```

To build only the core and the MCP server, on macOS, Windows or Linux:

```sh
cargo build --release --package plec-mcp
```

## How it is built

A Rust core holds all the logic. The macOS app is native SwiftUI on top of it, and the MCP server is a thin adapter over the same core. Team sync is a client in the same repository; the sync server it talks to is run by Plec and is not part of this repository. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

One rule is unusual: the code contains no comments. Names carry the meaning, and explanations live in `docs/`. CI enforces it.

## Roadmap

- Native Windows app. The core, the server and the file format already run on Windows; the plan is in [docs/WINDOWS.md](docs/WINDOWS.md).

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately as described in [SECURITY.md](SECURITY.md).

## Acknowledgements

The agent logos shown in the welcome tour come from [Simple Icons](https://simpleicons.org) (CC0). They are trademarks of their owners and appear only to show which clients can connect.

## License

MIT, see [LICENSE](LICENSE).
