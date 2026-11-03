# Webuildfy (macOS)

SwiftUI macOS app scaffold modeled after the RustWinBridge (`/Applications/www/os`) repo layout: **`apps/`** for deliverables, **`scripts/`** for builds, **`dist/`** for output.

The [Webuildfy iPhone app](IOS/README.md) lives in `IOS/` and runs independently in the iPhone simulator.

## Requirements

- macOS 14+
- Xcode Command Line Tools (`xcode-select --install`)
- [Rust](https://rustup.rs) (builds `webuildfy-agent`, `webuildfy-actions`, optional DB FFI)
- [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg`) recommended — local grep/glob tools in the coding agent use it
- A **Cursor API key**, or the official native **Codex CLI + ChatGPT sign-in**, configured in **Settings → Coding Agent**

## Run the app (recommended)

Builds the Swift app, embeds Rust sidecars (`webuildfy-agent` + `webuildfy-actions`), opens the dev bundle:

```bash
./scripts/run-macos-app.sh
# same as ./scripts/run-macos.sh
```

Preflight only:

```bash
./scripts/check-dev-env.sh
```

## Build `.app` bundle (release)

```bash
./scripts/build-macos-app.sh
open dist/Webuildfy.app
```

Release app + DMG:

```bash
./scripts/build-macos-dmg.sh
```

Everything (Rust + release `.app`):

```bash
./scripts/build-all.sh
```

## Rust / coding agent only

```bash
./scripts/build-sidecars.sh debug    # cursor-sdk + webuildfy-agent + webuildfy-actions
./scripts/run-agent-dev.sh debug     # stdin JSON host (debug)
```

Choose **Settings → Coding Agent → Coding engine** to use **Rust SDK** or
**Official Cursor bridge**, or **OpenAI Codex**. Existing settings keep Rust until you switch. The
bridge downloads the official, checksum-verified **v1.0.39** standalone release
on first use; no separate Node installation is needed. Stop active tasks before
switching. Conversations are stored separately for each engine.

The official bridge uses Cursor's native tool behavior. Live steering, custom
approval prompts, web-fetch blocking, and outside-project command rules remain
Rust-only; Settings explains this before selecting the bridge. Both engines use
the existing task UI, project context, image/media preparation and checkpoints.

The Rust Cursor runtime is a partial port of `@cursor/sdk` 1.0.38. See
[its support matrix and verification instructions](crates/cursor-sdk/README.md)
for supported features and current limits.

Codex uses the official local App Server with managed ChatGPT browser/device-code
sign-in, sandboxed tools, usage limits, and separate persistent conversations.
It shares the existing task, approval, steering, and checkpoint workflow. See the
[Codex integration guide](crates/codex-sdk/README.md) for installation, optional
native bundling, the Rust API, tests, and limitations.

## SwiftPM without bundling (advanced)

Sidecars must exist under repo `target/debug/` (run `./scripts/build-sidecars.sh` first):

```bash
cd apps/macos
swift run
```

## Coding-agent browser verification

Coding tasks now receive the existing authenticated WebKit preview as callable
MCP tools in the Rust Cursor runtime, official Cursor bridge, and Codex. No extra
browser, testing dependency, or preview-model API key is needed for direct tools.
Codex's connection is configured per workspace session, including resumed
sessions, using its [App Server MCP configuration](https://learn.chatgpt.com/docs/app-server).

The normal task instructions include relevant implementation, browser testing,
diagnostics, fixes, and retesting within the original request. UI tasks receive
screenshots as images to inspect and compare with supplied design references.
Read-only questions do not trigger browser testing. Coding tasks may run existing
lint, formatting, non-emitting type checks, and relevant tests. They must inspect
scripts and lifecycle hooks first, skip checks requiring builds, and leave active
dev servers and their output/cache directories alone. All engines receive this
policy. The Rust runtime additionally rejects recognized build invocations,
including package lifecycle hooks and persistent-shell input; Codex rejects
recognized builds when they request execution approval. The official bridge and
Codex commands that do not request approval rely on the task policy, rather than
a universal shell interception mechanism.

| Tool | Purpose |
| --- | --- |
| `preview_navigate` | Open a test URL, reload, back, or forward |
| `preview_snapshot` | Visible text, numbered controls, viewport, and overflow |
| `preview_interact` | Click, type, key, and scroll using the existing interaction scripts |
| `preview_wait` | Bounded wait for a page, text, or selector |
| `preview_viewport` | Exact custom CSS dimensions; restore after testing |
| `preview_screenshot` | Return the viewport image directly to the coding agent |
| `preview_diagnostics` | Console/runtime errors, failed requests, visible errors, configured test URLs, and existing server/build logs |
| `preview_report` | Record tested behavior, screenshot sizes, fixes, unresolved issues, and verification limits |

Responsive checks use 375 × 812, 768 × 1024, 1440 × 900, and 1920 × 1080,
or custom sizes from 240–2560 pixels wide and 240–1600 pixels high. The preview
must remain visible for viewport changes; the tool checks the actual dimensions
and reports failures. Screenshots contain the current viewport, so below-fold
content requires scrolling and another capture. This uses WebKit, not a separate
Chromium browser, and does not add cross-origin frame automation.

The bridge binds only to loopback with a private capability URL. Calls require
an active task ID. Project action preview origins and the current localhost
preview are authorized testing environments; additional origins require approval
for that task. Redirects and popups cannot bypass the boundary. Routine navigation, clicks, typing, scrolling, and keypresses run autonomously.
Controls indicating deletion, database migrations, irreversible resets, or other
consequential actions use the existing plain-language approval and voice flow. Approvals are checked against the original page and
control before input executes. Ending a task resolves pending approvals, cancels
typing, and restores its viewport. Concurrent tasks cannot control the same tab.

Each run has a 96-action limit, waits are bounded, and an identical failed check
stops after three failures. Reports include missing screenshot/diagnostic evidence
instead of treating it as a pass. Provider availability, application credentials,
and model compliance still affect end-to-end verification; unavailable checks
must be reported explicitly in the task's final answer.

Codex trusts only this app-owned server to dispatch calls; the workspace executor
still enforces its own origin and interaction approvals. Command/file approvals
and other servers' policies are unchanged.

Run browser integration checks with
`swift test --package-path apps/macos --filter CodingPreviewToolTests`.
Rust MCP transport and Codex session tests run with
`cargo test -p cursor-sdk -p webuildfy-codex-sdk -p webuildfy-agent --lib --bins`.
Opt-in live checks use the saved coding account in a temporary fixture workspace:
set `WEBUILDFY_LIVE_PREVIEW_TEST=1` for direct tool/approval verification or
`WEBUILDFY_LIVE_PREVIEW_UI_TEST=1` for an ordinary UI request that must implement
and verify its own change. These tests call the configured provider.

## Project layout

```
apps/macos/Sources/
  App/              Entry point, lifecycle
  Core/             Config and shared app state
  DesignSystem/     Colors, typography, reusable UI
  Features/Starter/ Electron-matched starter (choose a space)
  Features/Home/    App shell / content root
scripts/            Build and run helpers (see table below)
dist/               Generated app bundle (gitignored)
```

```
crates/
  cursor-sdk/       Rust Cursor runtime (recovery, tools, persistent PTYs, media)
  agent/            `webuildfy-agent` binary (embedded in .app)
  actions/          `webuildfy-actions` binary (embedded in .app)
  db/               SQLite + migrations (Refinery), CLI `webuildfy-db`
  ffi/              Static lib (optional CLI / future native linking)
```

### Scripts

| Script | Purpose |
| --- | --- |
| `run-macos-app.sh` / `run-macos.sh` | Dev: preflight, build debug `.app`, launch |
| `build-macos-app.sh` | Release `.app` with embedded sidecars |
| `build-macos-dmg.sh` | Signed DMG installer |
| `build-all.sh` | DB FFI + sidecars + release `.app` |
| `build-rust.sh` | DB FFI + tests + sidecars |
| `build-sidecars.sh` | `cursor-sdk`, `webuildfy-agent`, `webuildfy-actions` |
| `check-dev-env.sh` | Swift, Rust, icons/sounds, optional `rg` warning |
| `ensure-macos-resources.sh` | Verify icon + UI sounds in repo |
| `ensure-rust-toolchain.sh` | Load `cargo` from rustup |
| `run-agent-dev.sh` | Foreground agent for JSON debugging |
| `test-coding-agent-from-db.sh` | Smoke test: Cursor key from `webuildfy.db`, tool-free PONG reply. Set `AGENT_TEST_TASK` and `AGENT_TEST_EXPECT` for greetings or simple questions; optional `AGENT_TEST_PROJECT`, `AGENT_TEST_TIMEOUT`, `AGENT_TEST_PREVIEW_URL`, and `AGENT_TEST_CONTEXT_ITEMS` (JSON array) reproduce workspace context. |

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
