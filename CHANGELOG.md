# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.6.0] - 2026-12-11

### Added

- A space can have its own tabs. Each tab is a kind of note with its own name, folder, icon, color, default view and fields, and the tabs are described in `space.yaml` in the space folder. Settings, Tabs adds, renames, reorders, hides and removes tabs and their fields, and editing `space.yaml` by hand works too: the open app and agents pick up the change right away. A space without `space.yaml` stays exactly as it was. The format is described in [docs/DATA_FORMAT.md](https://github.com/alqzowskiy/plec/blob/main/docs/DATA_FORMAT.md#space-description).
- A new space starts from a preset: Research, with the papers, concepts, ideas and directions you know; Project, memory about a code project with Overview, Modules, Decisions, Terms and Tasks; or Blank, with a single Notes tab. The names of the tabs follow the language of the space.
- Fields can hold a date, a checkbox, a number or a link, besides text, lists and choices. Files edited by hand are read leniently: `yes` and `no` work for a checkbox, and a date with a time keeps the date. Lists can be filtered and sorted by any field.
- When `space.yaml` has a mistake, the space opens with its last working tabs and says what is wrong. Plec never overwrites the file on its own.
- The whole app follows the tabs of the space: the sidebar with its counts, ⌘1 to ⌘9, the colors in the graph, New (⌘N), Quick Open, the Create buttons on Home, the choice offered for a link to a note that does not exist yet, and cards on boards. Paper import and BibTeX export are offered only in a space with Papers, and Quick Capture saves text into the first tab of a space without Ideas.
- A card of any tab shows all its fields. A date has a date picker and a button to clear it, a checkbox is a checkbox, a number has its own field, and a link has a button that opens it in the browser. Cards of your own tabs start with a plain prompt instead of the research guidance.
- Creating a Project space asks for the folder with its code; you can skip that and choose it later. Research still offers the example notes. A problem in `space.yaml` shows as a banner on Home and in Settings, Tabs, with Reload to read the file again, and the Tabs pane waits with changes until the file is fixed.
- In a shared space the tabs are shared too. A change to `space.yaml` reaches the whole team, and notes in your own tabs sync like any other. Teammates still on 0.5.0 keep working without losing anything; they just do not see the new tabs.
- The MCP server works with the tabs of the space: its tools take their type ids and fields, the new `describe_space` tool lists the tabs with their fields, and agents are told when the tabs change.
- Agent work shows up while it happens. When an agent connected through MCP creates or changes a note, its node pulses softly for a few seconds in the graph on Home and in the local graph next to an open note. With Reduce Motion on, the node gets a still ring that fades instead.
- A small notice at the bottom of the window says what the agent did, for example "Claude Code changed 3 notes" or "An agent created “Entropy”", and Show opens Agent Activity. Changes that arrive within two seconds of each other share one notice. It fades after a few seconds, stays while the pointer is on it, never takes keyboard focus and never appears for your own edits.
- Agent Activity in the sidebar shows how many agent changes arrived since you last opened it in this space, including changes made while Plec was closed. Opening it clears the count, and a restart does not bring it back. Changes synced from teammates are not counted.
- Every tab can be shown as a list, a table or a kanban, picked with the new switcher at the top of the list. A tab opens in the view chosen for it in Settings, Tabs, and Plec remembers your own choice for each tab in each space.
- The table shows the title, the properties of that kind of card, its tags and when it last changed. Click a column header to sort by it, and right-click the headers to hide or show columns, which is remembered too. Double-click a cell to change its value in place. Status and Stance open a menu with one click, and lists such as Authors or Tags open the same suggestions as in the card. Arrow keys move through the rows and Return opens the selected one. The card opens next to the table, or over it when the window is narrow.
- The kanban has a column for each choice, for example each reading status of papers or each status of ideas, and a No value column when some cards have none. Drag a card to another column to change its value, or use Move to in its menu. A card shows its title and up to two other values, and Group by switches between choice properties when there is more than one. Concepts and directions have no choice property, so the kanban is not offered for them.
- A change made in the table or the kanban is saved into the file like any other edit. If the file was changed elsewhere in the meantime, the change is not saved, the value goes back and a message says so.
- Typing #tag in the filter field keeps only the cards with that tag, in the list, the table and the kanban.
- A Project space is the memory of a code project that an AI agent keeps current. A note lists its `sources`, the files and folders of the code it describes, and the commit it was last checked at. Plec compares them with git and marks a note whose sources changed since then as stale, in the lists and at the top of the note. The note shows its sources with the changed ones marked, and Mark as Checked records the current commit. Without git, a source newer than the note makes it stale.
- Settings, Spaces chooses the code folder of a Project space and keeps it relative to the space when possible. Home says when the folder is not chosen or cannot be found.
- The MCP server has tools for agents in a Project space: `project_brief` starts a session from a short brief instead of the whole codebase, `recall` finds the notes about a topic, `stale_notes` lists the notes to refresh with the files that changed, `mark_verified` records the commit a note was checked at, and `record_session` keeps a Session log. The `map_project` prompt reads a project once and fills its memory with small notes. Everything an agent writes shows up in Agent Activity and can be undone.

## [0.5.0] - 2026-12-11

### Added

- Opening a paper shows its PDF right next to the note, with page numbers, zoom, find, highlights and quotes into the note. While the PDF downloads, its place shows how far along it is. A paper without a PDF offers Download PDF there when it comes from arXiv and Attach PDF… otherwise, and a PDF file can simply be dropped in. A failed download can be tried again. The reader still opens in its own window too.
- Importing a paper from an arXiv link or identifier also downloads its PDF into the space, in the background, so the import itself is as quick as before. The same happens for the arXiv papers of a BibTeX library, two at a time, and for a paper link sent through quick capture. A paper whose PDF is already there is not downloaded again, and typing in the note while the PDF arrives no longer reports a change made elsewhere.
- The `import_arxiv` tool of the MCP server takes `download_pdf` to fetch the paper's PDF along with it. It is off by default, so an agent importing many papers does not download every PDF. If the download fails, the paper is still imported and the answer says why.
- Teams are managed in the app. Settings, Account lists your teams with their members, lets you create a team with just a name, invite people by email, revoke an invitation, remove a member and leave a team. The website is only for signing in.
- Invitations sent to you appear in the space menu, on the home page and in Settings, Account, with Accept and Decline. The link in the invitation email opens Plec there.
- Share Space works without a team: it creates one with a suggested name and can invite people by email in the same step.
- You can see who is in which file. A teammate's initials appear next to the note, paper or board they have open, in the lists and the sidebar, at the top of the open note or board, and as a ring on its node in the graph. "Is editing" means they typed or moved something in the last few seconds.
- Back and Forward in the Go menu and above the sidebar, with ⌘[ and ⌘]. They step through the lists, objects, boards and Home you have opened in the current space. Following a link from an object keeps the list you were in, so Back returns you exactly there.
- When nothing in Quick Open has exactly the name you typed, it offers to create a paper, concept, idea, direction or board with that name.
- Ideas can be filed under directions, the way papers and concepts already are, so a direction lists the ideas that belong to it. The MCP server accepts `directions` for ideas too.
- The [[ link list can also say how the two objects relate. Tab and Shift-Tab step through Mention, Supports, Contradicts, Builds on, Part of and Relates to while the list is open, and picking a link with a type adds the typed relation along with the link.

### Changed

- On a paper, the links panel starts hidden to leave room for the PDF, and the PDF can be hidden with the new button next to it in the paper's header. Both choices are remembered.
- Opening a board now tells your teammates you are on it, like opening a note.
- Invite next to the space name opens the invitation form in the app and is shown only to team admins.
- Each space reopens where you left it: the list, object, board or other view you last had open, also after a restart. If that item no longer exists, the space opens at Home.
- Home starts with the objects and boards you opened recently, followed by buttons to create a paper, concept, idea, direction or board or to import a paper. The list of boards, which the sidebar already shows, is gone from Home, and recently changed objects no longer repeat the ones you opened.
- Choosing a list with nothing selected shows what to do next, with a button to create an item of that kind, instead of an unlabeled graph. Trash explains itself the same way.
- Quick Open (⌘K) with an empty search starts with the objects and boards you opened most recently in the current space. Each space keeps its own short list.
- The filter field above a list says what it filters, for example "Filter Concepts".
- ⌘N on Home, in a tag, in Agent Activity or in Trash asks what to create instead of quietly adding a paper.
- An idea shows Pipeline stage only when its file already has one, so new ideas no longer offer stages taken from one particular research plan.
- A new card starts with an empty title field that is ready for typing and says what to name it. Nothing is written to the space until the card has a title or some text, so a card left empty disappears instead of leaving an “Untitled” file behind. A card with text but no title is named after its first line, and Return in the title moves on to the text.
- A direction no longer has a Description field that repeats its text. A description written by an earlier version shows as the first paragraph of the text and moves into it for good the first time you edit that text; just opening the direction leaves its file as it is. The example directions of a new space describe themselves in their text, and the MCP server asks agents to do the same.
- Clicking a link to something that does not exist yet asks whether to create a concept, an idea, a direction or a paper, instead of always creating a concept.
- The empty text of a card suggests what to write for its kind: a definition and an example for a concept; the claim, why it might be true and how to test it for an idea; the scope and the open questions for a direction.
- Properties sit right under the title as a compact list of labels and values instead of a collapsible box, and an empty value no longer looks like one. Typing in Directions or Tags suggests matching ones as you type, and Directions offers Create direction to make a new direction and file the card under it in one step. Arrow keys pick a suggestion, Return adds it and Delete in an empty field removes the last one.
- An open card gets more room to write. The list next to it can be hidden with the new button at the top left of the card and brought back the same way, and in a narrow window it steps aside by itself and opens over the card when you ask for it. The links panel starts hidden unless you turned it on, and it closes by itself when the window is too narrow for it.
- Links in the text, typed relations, links from other objects and boards come together in one Connections area under the text. Each link there shows how the two relate and gets a type, such as Supports or Builds on, from the menu next to it, and a link to something that does not exist yet offers to create it. The panel beside a card now holds only its local graph, and hovering Directions or Tags explains what each is for.

### Fixed

- Install and Relaunch in the update window quits Plec and opens the new version with one press. Before, the update only took effect after closing the window with Esc and quitting by hand. The fix is in the new version, so the update from 0.4.0 still needs that one last time.

## [0.4.0] - 2026-12-10

### Added

- Team mode. Share a space with your team and edit it together at the same time. Everyone keeps the space as plain files on their own Mac, and Plec keeps the copies in sync: edits to the same note are merged instead of overwriting each other, boards merge card by card, and changes made by agents or in other editors are shared too. Team mode is optional and free for now. How it works and what is stored on the server is described in [docs/TEAM.md](https://github.com/alqzowskiy/plec/blob/main/docs/TEAM.md).
- Sign in from the new Account tab in Settings. Teams are created and managed at sync.plec.dev.
- Share Space in the space menu uploads the current space to a team, and Team Spaces in the same menu opens a teammate's space in a new folder.
- The home page of a shared space shows who is online and what they are looking at, and a status dot says whether your copy is synced, still sending changes or offline. Changes made offline are kept on your Mac and sent when the connection comes back.

## [0.3.2] - 2026-12-09

### Fixed

- Leaving a note while it says "This object was changed elsewhere" no longer throws away your edits. Your version is saved as a separate note, and the app tells you its name.
- Quitting the app saves a title or note text you were still typing.
- ⌘⌫ on a board deletes the selected cards instead of moving the whole board to the trash, and ⌘0 resets the board zoom instead of going to Home.
- When an agent changes a board while you are editing it, your change is combined with theirs instead of being undone. If a board cannot be saved, your change stays on screen and the app says so.
- Opening an existing folder as a space no longer adds the example notes to it.
- Highlighting a PDF writes the file safely, checks that it opens, and first keeps a copy of the original in the space's `.plec/backups` folder.
- The app no longer reads the Documents folder at launch or while you type the name of a new space.
- The local graph of an object shows all of its links in spaces with more than 2000 objects.

## [0.3.1] - 2026-12-07

### Changed

- The app is signed with a Developer ID certificate and notarized by Apple, so macOS opens it without a security warning. After this update macOS may ask once more for the permissions the app already had.

## [0.3.0] - 2026-12-07

### Changed

- The app is now called Plec. Existing spaces, settings and agent connections carry over: the internal `.plura` folder of a space becomes `.plec` the first time the space is opened, and Settings offers to update each connected agent.
- The MCP server binary is now `plec-mcp`, and agents list the server as `plec`.
- New look: the knowledge graph lives behind the whole window, panels float over it, and opening an object moves the graph to its node.
- Dark appearance by default, with a choice of dark, light or the system setting.
- Papers are a dense sortable list instead of a table. An object shows its properties in a collapsible panel and its links, backlinks and local graph beside the note.
- Wide boards open at a readable zoom.
- The app runs on macOS 15 and newer. Liquid Glass is used on macOS 26 and newer.

## [0.2.1] - 2026-12-06

### Added

- Settings button at the bottom of the sidebar and a Settings item in the space menu.

### Fixed

- The note about network use in Settings now mentions doi.org.

## [0.2.0] - 2026-12-06

### Added

- PDF reader: read a paper next to its note, highlight in four colors, and turn a highlight into a quote with its page number. Highlights are saved in the PDF itself.
- Tables and images in notes: Markdown tables with Tab between cells, pasted and dropped images saved inside the space.
- Quick capture: a global shortcut opens a small panel over any app, and captured items wait in the inbox on the home page.
- Agent Activity: everything an agent changed, with undo for one change or a whole session.
- Import by DOI and from BibTeX files, export of papers as BibTeX, and a one-click citation.
- Export of a whole space as a web page or a PDF.
- MCP server: `import_doi`, `import_bibtex`, `export_bibtex` and eight ready-made prompts.

### Changed

- Papers have a `doi` field.
- Import from arXiv became Import Paper and accepts arXiv references, DOIs and BibTeX.

### Fixed

- The interface tests no longer show windows on screen while they run.

## [0.1.0] - 2026-12-06

### Added

- Vault format: papers, concepts, ideas and directions as Markdown files with YAML frontmatter, boards as JSON Canvas files. The vault opens in Obsidian.
- Index with full-text search, typed relations, `[[links]]` and backlinks, rebuilt from the files at any time.
- Starter data in English and Russian: seven directions, the main hypothesis, the Pipeline and Hypothesis boards.
- arXiv import by link or identifier without duplicates, and PDF download into the vault.
- Trash with restore.
- Optimistic locking by content revision and atomic file writes.
- Live pickup of changes made by other programs.
- MCP server `plura-mcp` with 20 tools for objects, search, relations, boards and spaces.
- The MCP server names the space in every answer, warns when the app is showing another one, and lets the agent list and switch spaces.
- One-click connection for Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code and Windsurf, each with a reviewable change and a backup.
- macOS app: three columns, a paper table, an object page with a Markdown editor, boards, quick open with ⌘K.
- Update checks against GitHub releases with one-click installation.
- A welcome tour on first launch and a What’s New window.
- Spaces: a separate folder per project, switched from the sidebar. The app starts by creating the first one.
- A home page for each space with counts, recent changes and a graph of connections.
