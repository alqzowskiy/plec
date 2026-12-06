# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
