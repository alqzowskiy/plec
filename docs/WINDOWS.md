# Plura on Windows

Version 1 ships a native macOS app. A Windows app is planned, and the project is laid out so that it needs a new user interface and nothing else.

## What already works on Windows

These parts are plain Rust, and CI builds and tests them on `windows-latest` for every push:

- `plura-core`: the vault format, the index, search, links, boards, arXiv import, file watching, the trash;
- `plura-mcp`: the MCP server. Release builds are published for x86_64 and arm64;
- the agent connection logic for Claude Desktop, Claude Code, Codex, Gemini CLI, Cursor, VS Code and Windsurf, including the Windows locations of their settings files;
- the registry of spaces and the default folder for new ones, `%USERPROFILE%\Documents\Plura Spaces`.

A Windows user can already point Claude Desktop at `plura-mcp.exe` and work with a vault through Claude, and open the same vault in Obsidian.

## What has to be built

Only the user interface layer, following the macOS app in `apps/macos`:

1. the three-column window: sidebar, list, detail;
2. the paper table and the lists of the other types;
3. the object editor: field chips and tokens, the Markdown editor with `[[` completion, the backlinks panel;
4. the canvas: pan and zoom, cards, arrows, sections, snapping, undo;
5. quick open, arXiv import, trash, settings.

The interface holds no logic of its own. It calls the same API the macOS app calls and redraws when the core reports a change.

## Recommended approach: WinUI 3 and C#

`plura-ffi` exports the core through [UniFFI](https://mozilla.github.io/uniffi-rs/). The Swift bindings for macOS are generated from it, and C# bindings are generated from the same crate with [uniffi-bindgen-cs](https://github.com/NordSecurity/uniffi-bindgen-cs).

The API of `plura-ffi` is kept suitable for both languages on purpose:

- records, enums and one object, with no Swift-only types;
- synchronous calls that the interface runs off its main thread, so no async runtime has to be bridged;
- one foreign-implemented observer interface for change notifications, called from a background thread.

Steps for a first Windows build:

1. Build `plura-ffi` as a dynamic library for `x86_64-pc-windows-msvc` and `aarch64-pc-windows-msvc`.
2. Generate the C# bindings with `uniffi-bindgen-cs` pinned to the release that matches the UniFFI version in `Cargo.lock`.
3. Create the WinUI 3 project in `apps/windows`, reference the bindings, and ship the library and `plura-mcp.exe` next to the executable.
4. Port the screens in the order listed above. The canvas is the largest piece; Win2D is the natural fit for it.
5. Add a Windows job to `ci.yml` and a Windows package to `release.yml`.

## Alternative: one interface with Tauri

A single web-based interface on [Tauri](https://tauri.app) would serve Windows, Linux and macOS from one code base. This is open for discussion with contributors.

| | WinUI 3 with C# | Tauri |
|---|---|---|
| Look and feel | Native controls, system behaviors for free | Web content in a system web view, native feel has to be recreated |
| Code shared with macOS | The Rust core | The Rust core and the whole interface, if macOS moved too |
| Core access | Generated C# bindings | Direct Rust calls, no bindings |
| Canvas performance | Win2D, GPU accelerated | Depends on the web view, needs care at 500 cards |
| Linux | Not covered | Covered |
| Cost | A second interface to maintain | A rewrite of the existing macOS interface, or two different interfaces |
| Fit with the project goal | Matches the requirement of a native interface per platform | Conflicts with it |

The project asks for an interface that is native on each platform, so WinUI 3 is the default plan. Tauri stays a reasonable choice for a community-maintained Linux build, since the core does not care which interface sits on top of it.

## How to help

Open an issue before starting so the work can be coordinated. Changes to `plura-ffi` that make the API easier to use from C# are welcome at any time, as long as the macOS app keeps building.
