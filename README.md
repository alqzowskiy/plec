# Plura

<img src="docs/images/icon.png" width="96" alt="Plura icon">

Plura is an open-source workspace for research: papers, concepts, ideas and visual boards. It is built for the person doing the thinking. You collect what you read, write down what you understand, and lay it out until the connections show.

Your knowledge base is a folder of plain Markdown and [JSON Canvas](https://jsoncanvas.org) files on your disk. It opens in Obsidian as is. There is no account, no cloud and no telemetry. The only network use is importing papers from arXiv and by DOI, and a daily check for a new release.

There is no AI inside the app. Plura ships an MCP server instead, so Claude or any other MCP client can do the mechanical work for you: import papers, fill in fields, arrange a board, search. The writing stays yours.

[Русская версия](README.ru.md)

![Plura main window](docs/images/main-window.png)

## What it does

- **Four kinds of objects.** Papers, concepts, ideas and directions, each with the fields that matter for it, plus tags and typed relations: relates to, supports, contradicts, builds on, part of.
- **Links that work everywhere.** Type `[[` to link to anything. Backlinks appear on their own, and renaming an object rewrites the links that point to it.
- **Spaces.** Keep each project in its own space, a separate folder with its own objects and boards, and switch between them from the sidebar.
- **Home and graph.** Every space opens on a home page with its numbers, recent changes and a graph of how its objects connect, like the graph view in Obsidian.
- **Boards.** An infinite canvas with cards, text notes, sections and labeled arrows. Drag objects in from any list.
- **Paper import.** Paste an arXiv link or a DOI and get the title, authors, year and abstract. A BibTeX file brings in a whole library. Importing the same paper twice opens the one you have, and papers go back out as BibTeX or as a ready citation.
- **PDF reader.** Read a paper next to its note, highlight in four colors, and turn a highlight into a quote in the note with its page number. Highlights are saved in the PDF itself, so Preview and other readers show them too.
- **Tables and images in notes.** Standard Markdown tables with Tab between cells, and images you paste or drop are saved inside the space.
- **Quick capture.** Press ⌥Space in any app, type a thought or paste a paper link, press Return and keep working. Captured items wait in the inbox on the home page.
- **Fast search.** Full-text search across everything, and quick open with ⌘K.
- **Works with your agent.** Connect Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code with Copilot or Windsurf from Settings in one click. Changes an agent makes appear in the open window right away, and the agent always says which space it is working in. Everything an agent changed is listed under Agent Activity, where one change or a whole session can be undone.
- **Export.** A whole space as one web page or a PDF, with its boards drawn.
- **Keeps itself current.** Plura checks GitHub for a new release once a day and installs it in one click. What changed is shown before you update and again in the What's New window. The check can be turned off.
- **Safe with other tools.** Edit the same folder in Obsidian, sync it with iCloud Drive or Dropbox, or keep it in git. Plura notices outside changes and never overwrites an edit it has not seen.

![Pipeline board](docs/images/board.png)

## Install

Plura runs on macOS 15 or newer, on Apple silicon and Intel. On macOS 26 and newer its panels use Liquid Glass; older systems get plain translucent panels.

1. Download `Plura-macos-universal.zip` from the [latest release](https://github.com/alqzowskiy/plura/releases/latest).
2. Unzip it and move `Plura.app` to Applications.
3. Open it and create your first space. A space is a folder for one project; new ones go to `~/Documents/Plura Spaces`. You can start empty or with example research notes.

Releases are not notarized by Apple yet, so macOS refuses the first launch. To allow it, open System Settings, go to Privacy & Security, scroll to the message about Plura and press Open Anyway. You only do this once. If you prefer, build the app yourself as described below.

## Connect an agent

1. In Plura, open Settings and choose the Agents tab.
2. Press Connect next to Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code or Windsurf. Plura shows the exact change to that agent's settings file, saves a backup and adds one entry.
3. Restart the agent.

Then ask it things like:

> Import these five arXiv papers and put them in the Diagnosis section of the Pipeline board.

> Which papers in my vault contradict the main hypothesis?

The server also brings ready-made requests, such as a weekly review, an inbox triage or a stress test of the main hypothesis. Clients that support prompts show them in their own menu.

For any other MCP client, use the copy button next to an agent and paste the entry into the client configuration. The server also runs on its own on Windows and Linux; binaries are attached to every release. All tools are described in [docs/MCP.md](docs/MCP.md).

## Your data

```
Plura/
├── Papers/        Markdown files
├── Concepts/
├── Ideas/
├── Directions/
├── Boards/        JSON Canvas files
├── Attachments/   PDF files and images
└── .plura/        index, trash and the agent activity journal
```

Every object is a Markdown file with YAML frontmatter, named after its title. Boards are standard JSON Canvas 1.0 files. The whole format is specified in [docs/DATA_FORMAT.md](docs/DATA_FORMAT.md).

## Keyboard

| Shortcut | Action |
|---|---|
| ⌘K | Quick open and search |
| ⌘N | New object of the current type |
| ⇧⌘N | New board |
| ⇧⌘A | Import a paper |
| ⌥Space | Quick capture, from any app |
| ⌘1 to ⌘4 | Papers, Concepts, Ideas, Directions |
| ⌘F | Filter the current list |
| ⌘⌫ | Move to trash |

## Build from source

You need Rust stable, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/alqzowskiy/plura.git
cd plura
scripts/build-macos.sh
open dist/Plura.app
```

To build only the core and the MCP server, on macOS, Windows or Linux:

```sh
cargo build --release --package plura-mcp
```

## How it is built

A Rust core holds all the logic. The macOS app is native SwiftUI on top of it, and the MCP server is a thin adapter over the same core. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

One rule is unusual: the code contains no comments. Names carry the meaning, and explanations live in `docs/`. CI enforces it.

## Roadmap

- Native Windows app. The core, the server and the file format already run on Windows; the plan is in [docs/WINDOWS.md](docs/WINDOWS.md).
- Notarized releases.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately as described in [SECURITY.md](SECURITY.md).

## Acknowledgements

The agent logos shown in the welcome tour come from [Simple Icons](https://simpleicons.org) (CC0). They are trademarks of their owners and appear only to show which clients can connect.

## License

MIT, see [LICENSE](LICENSE).
