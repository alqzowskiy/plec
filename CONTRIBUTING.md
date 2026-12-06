# Contributing to Plura

Thank you for helping. Bug reports, ideas, documentation fixes and code are all welcome.

For anything larger than a small fix, please open an issue first so we can agree on the direction before you spend time on it.

## Project layout

| Path | Contents |
|---|---|
| `crates/plura-core` | All logic: vault format, index, search, links, boards, arXiv import |
| `crates/plura-mcp` | MCP server over stdio |
| `crates/plura-ffi` | UniFFI wrapper used by native interfaces |
| `apps/macos` | SwiftUI app |
| `xtask` | Repository automation |
| `docs` | Documentation |

Logic belongs in `plura-core`. The app and the MCP server stay thin, which is what keeps a Windows interface possible. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Building

Requirements:

- Rust stable, installed with [rustup](https://rustup.rs). The toolchain file selects the right components.
- For the macOS app: macOS 26 or newer and Xcode 26 to build and test (the built app runs on macOS 15 and newer), and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

The core and the MCP server, on any platform:

```sh
cargo build --workspace
```

The macOS app, in one command:

```sh
scripts/build-macos.sh
```

It builds the Rust code for both architectures, generates the Swift bindings, builds the app and places `plura-mcp` inside the bundle.

## Tests and checks

Run these before opening a pull request. CI runs the same commands on macOS, Windows and Linux.

```sh
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
scripts/check-no-comments.sh
```

The Swift tests of the macOS app, including window snapshots of the main screens:

```sh
scripts/test-macos.sh
```

Timing budgets on a vault of 10 000 objects are checked in release mode:

```sh
cargo test --release --package plura-core --test performance
```

One test talks to arxiv.org and is skipped by default:

```sh
cargo test --package plura-core --test arxiv_live -- --ignored
```

## The no-comments rule

The code base contains no comments. This covers Rust, Swift, shell scripts, YAML and TOML, tests included: no `//`, no `///`, no `/* */`, no `#` lines, no `TODO`.

What to do instead:

- Choose names that say what a thing is and why it exists. Extract a well-named function when a block needs explaining.
- Put explanations of behavior and design into `docs/` or the README.
- Put the reason for a change into the commit message and the pull request.
- Let tests describe behavior through their names.

Exceptions:

- generated files, which live in `apps/macos/Generated/` and are not committed;
- `Cargo.lock`, which Cargo writes;
- the `#!` line at the top of a script.

`scripts/check-no-comments.sh` enforces the rule and CI fails when a comment appears. Schema descriptions for MCP tools use attributes such as `#[schemars(description = "…")]`.

## Style

- Rust: `cargo fmt` and `cargo clippy -D warnings` clean. No `unsafe` outside generated code.
- Swift: Swift 6 language mode with strict concurrency, no warnings.
- Errors carry a message a person can act on. `plura-core` returns `PluraError`, and its `code()` is part of the MCP contract.
- User-facing text in the app exists in English and Russian.
- Changes to the file format are documented in [docs/DATA_FORMAT.md](docs/DATA_FORMAT.md) and must keep existing vaults readable. The vault has to keep opening in Obsidian.

## Commits

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org):

```
feat(core): resolve links that include the folder
fix(mcp): report the current revision on conflict
docs: describe the trash layout
```

Common types: `feat`, `fix`, `docs`, `test`, `refactor`, `perf`, `build`, `ci`, `chore`. Common scopes: `core`, `mcp`, `ffi`, `macos`.

Add user-visible changes to the Unreleased section of [CHANGELOG.md](CHANGELOG.md).

## Pull requests

- Keep a pull request focused on one change.
- Add or update tests for behavior you change.
- Describe what changed and why, and how you checked it.
- For interface changes, attach a screenshot in light and in dark appearance.

By contributing you agree that your work is released under the [MIT License](LICENSE).
