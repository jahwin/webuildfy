# Webuildfy (macOS)

SwiftUI macOS app scaffold modeled after the RustWinBridge (`/Applications/www/os`) repo layout: **`apps/`** for deliverables, **`scripts/`** for builds, **`dist/`** for output.

## Requirements

- macOS 14+
- Xcode Command Line Tools (`xcode-select --install`)

## Run (SwiftPM)

```bash
./scripts/run-macos-app.sh
```

Or:

```bash
cd apps/macos
swift run
```

## Build `.app` bundle

```bash
./scripts/build-macos-app.sh
open dist/Webuildfy.app
```

## Project layout

```
apps/macos/Sources/
  App/              Entry point, lifecycle
  Core/             Config and shared app state
  DesignSystem/     Colors, typography, reusable UI
  Features/Starter/ Electron-matched starter (choose a space)
  Features/Home/    App shell / content root
scripts/            Build and run helpers
dist/               Generated app bundle (gitignored)
```

```
crates/
  db/               SQLite + migrations (Refinery), CLI `webuildfy-db`
  ffi/              Static lib linked into the Swift app for bootstrap
```

### Database

- **Engine:** SQLite (local file, same approach as `webuildfy-electron` / Prisma).
- **Default path:** `~/Library/Application Support/com.webuildfy.macos/webuildfy.db`
- **Migrations:** applied automatically on app launch (Swift + system SQLite). SQL lives in `crates/db/migrations/` and is mirrored in the macOS app for the same schema.

Optional Rust CLI (requires [rustup](https://rustup.rs)):

```bash
./scripts/build-rust.sh debug
cargo run -p webuildfy-db -- migrate
cargo run -p webuildfy-db -- path
```

Add more Rust crates under `crates/` and register them in the workspace `Cargo.toml` when you need additional native logic beside the Swift UI.

### Workspace editor symbol navigation

Hover over a symbol to preview its definition, then click a destination to open it.
Use **⌘-click**, **F12**, or the **Go to Definition** context-menu item to jump directly.
Use **⇧F12** or **Find References** to list its usages (including callers).
The editor's **Back / Forward** buttons and **⌘[ / ⌘]** restore the previous file,
selection, and scroll position. Jumps retain unsaved buffers; **Open files** lets you
revisit them even after branching navigation history. **⌘S** formats the current file,
saves it, and keeps the editor open. Return continues the current indent and steps in
after `{`, `(`, `[`, or a Python `:`. Closing prompts if any visited file has unsaved edits.

Navigation uses local language services, including their import/module resolution
and project configuration. No packages are downloaded automatically:

| Files | Required local tool |
| --- | --- |
| TypeScript / JavaScript (including TSX / JSX) | Project-local or PATH `tsserver` from `typescript`; alternatively `typescript-language-server --stdio` with TypeScript installed |
| Python | `pyright-langserver --stdio` (from `pyright`) |
| Rust | `rust-analyzer` |
| Go | `gopls` |
| Swift | `sourcekit-lsp` (Swift toolchain) |
| C / C++ / Objective-C | `clangd` |

The editor reports missing tools and unsupported file types in the symbol popover.
Language services may need time to index and appropriate project configuration
(e.g. `tsconfig.json` or `compile_commands.json`). Destinations outside the configured
workspace roots cannot be opened. References are symbol usages, not an incoming-call
hierarchy. Language services are stopped when the editor session closes.

Run the navigation tests with `swift test --package-path apps/macos --filter WorkspaceSymbolNavigationTests`.
For the live TypeScript integration test, also set `WEBUILDFY_TEST_TSSERVER` to an
installed `typescript/lib/tsserver.js` and `WEBUILDFY_TEST_NODE` to the Node executable.
The clangd integration test runs when `/usr/bin/clangd` is available.

### Voice requests at the editor cursor or selection

While voice is active, the editor supplies its current file, cursor line/column,
exact selected ranges, surrounding code, and enclosing function from the language
service. You can say **“change the selected code,” “add a check here,”** or
**“simplify this function”** without repeating the file name. Cursor and selection
updates are silent. The footer displays the current line, column, and selection size.

Both Realtime and GPT-Live capture the editor target for the spoken request.
Direct requests about the selection, cursor, enclosing function, or whole open file
use the configured voice backend model and update the editor buffer. They do not
start a Cursor coding task. The edit stays unsaved until you save it; newer typing
or a closed editor prevents a stale backend result from replacing your work.

Broader repository tasks still use the coding agent. Those requests receive a
temporary, complete snapshot of the buffer, saved baseline, and selected text,
including unsaved edits and selections larger than the voice preview. Snapshot
attachments are removed when the run ends. The coding agent is instructed to
preserve draft edits and merge newer disk changes.

When a task returns, an unchanged draft refreshes from disk. If you kept typing,
your draft stays intact and **Review update** lets you inspect the agent's version
before choosing which buffer to keep. Saving is blocked until that conflict is
resolved. Function names require the configured language service; cursor and
selection context still work when it is unavailable.
