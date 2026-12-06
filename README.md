# Plura

Plura is an open-source research workspace for papers, concepts, ideas and visual boards. It is local-first: your knowledge base is a folder of plain Markdown and JSON Canvas files that also opens in Obsidian.

There is no built-in AI. The only integration is a bundled MCP server, so Claude or any other MCP client can read and edit the knowledge base while you stay in charge of the thinking.

[Русская версия](README.ru.md)

## Status

Early development. The first platform is macOS (native SwiftUI). The core and the MCP server are written in Rust and build on macOS, Windows and Linux.

## Repository layout

| Path | Contents |
|---|---|
| `crates/plura-core` | Models, vault storage, index, search, links, boards, arXiv import |
| `crates/plura-mcp` | MCP server (stdio) built on `plura-core` |
| `crates/plura-ffi` | UniFFI wrapper over `plura-core` for native UIs |
| `apps/macos` | SwiftUI application |
| `apps/windows` | Plan for the Windows UI |
| `xtask` | Repository automation, including the no-comments check |
| `docs` | Documentation |

## Building

Requirements: Rust stable. The macOS app also needs Xcode 26 and XcodeGen.

```sh
cargo build --workspace
cargo test --workspace
```

## Code rules

The source code contains no comments. Names carry the meaning, and documentation lives in `docs/` and in this README. The rule is enforced in CI:

```sh
scripts/check-no-comments.sh
```

## License

MIT, see [LICENSE](LICENSE).
