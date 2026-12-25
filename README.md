# Webuildfy

**Webuildfy** is a native macOS IDE for building websites and web apps. Organize work in spaces and projects, edit code, run dev servers, preview in an embedded browser, and use built-in AI to ship faster—all in one workspace.

## What you can do

### Organize your work

- **Spaces & projects** — Group sites and apps by client, product, or team and open them from a single launcher.
- **Multi-folder workspaces** — Work across monorepos and related repos in one project.
- **Project notes & memory** — Keep context the coding agent can use across sessions.

### Build and preview

- **Code editor** — Edit project files with tabs, search, symbols, and formatting helpers.
- **Live project preview** — Run your site in an embedded WebKit preview with responsive device sizes, auth pop-ups, and capture tools for sharing with the agent.
- **Project actions** — Define commands (for example `npm run dev`) with optional auto-run on open/close and tie them to preview URLs.
- **Integrated terminal** — Run shells and long-lived processes without leaving the app.
- **Preview welcome & sizes** — Customize default preview chrome and viewport presets per project.

### Ship with AI

- **Coding agent** — Chat-driven edits powered by the Cursor agent runtime (files, shell, grep, approvals, and steer-while-running).
- **Voice assistant** — Talk to your project with realtime voice; optional sign-in for Codex-backed voice on Mac.
- **Preview automation** — Let the agent navigate and interact with your running preview to verify fixes.
- **Git tools** — Stage, diff, commit, and branch from the workspace, with AI-assisted commit messages and branch names.
- **Visual handoff** — Crop regions of the preview or editor and send them to the agent as context.
- **Skills** — Attach agent skills relevant to your stack from the workspace.

### Connect your devices

- **Mobile catalog** — Pair an iOS companion to view the Mac live preview and coding session when sharing is enabled.

## Run Webuildfy on your Mac

### Released app (`.dmg` / `Webuildfy.app`)

| Requirement | Details |
| --- | --- |
| **macOS** | **14.0 (Sonoma)** or later |
| **Mac hardware** | Apple Silicon or Intel |
| **Disk space** | ~500 MB for the app; additional space for your projects |
| **Network** | Internet for AI features, package installs, and previews that load remote assets |

**macOS permissions** (prompted when you use each feature):

- **Microphone** — Voice agent and microphone access in project preview.
- **Speech Recognition** — Transcribing audio attachments for the coding agent.
- **Camera** — Only when a site in project preview requests camera access (you control each grant).

**Accounts & API keys** (configured in **Settings** inside the app):

- **Coding agent** — Cursor API key (required for AI coding).
- **Voice / text helpers** — Optional provider keys for commit summaries, memory, and voice (see **Settings → AI & Models**).
- **Codex** — Optional native Codex binary and sign-in for bundled realtime voice features.

Open the app from `dist/Webuildfy.app` after a local build, or mount `dist/Webuildfy-0.1.0.dmg` when you have a release build.

### Build from source (developers)

Use this when working in the repository and running `./scripts/run-macos-app.sh` or `./scripts/build-all.sh`.

| Requirement | Details |
| --- | --- |
| **macOS** | **14.0+** (matches the app target) |
| **Xcode Command Line Tools** | Swift 5.9+ — install with `xcode-select --install` |
| **Rust toolchain** | Install from [https://rustup.rs](https://rustup.rs); `cargo` must be on your `PATH` |
| **ripgrep** (recommended) | `brew install ripgrep` — used by the bundled coding agent for fast search |
| **Optional** | Reviewed **Codex** macOS binary if you enable Codex voice integration (`scripts/bundle-codex.sh`) |

Quick start:

```bash
./scripts/check-dev-env.sh   # preflight Swift + Rust + bundled resources
./scripts/run-macos-app.sh   # debug build and launch
# or
./scripts/build-all.sh       # release app → dist/Webuildfy.app
```

`CURSOR_API_KEY` in your shell is optional; the app stores the coding key in Settings.

## Repository layout

| Path | Purpose |
| --- | --- |
| `apps/macos/` | SwiftUI macOS application |
| `crates/` | Rust sidecars: coding agent, actions runner, media helpers, SDKs |
| `scripts/` | Build, run, and packaging scripts |
| `dist/` | Built `Webuildfy.app` and DMG (not committed; see `.gitignore`) |

## License

Webuildfy is released under the [MIT License](LICENSE). You may use, copy, modify, merge, publish, distribute, sublicense, and sell it without asking permission, as long as you include the license notice.

Bundled third-party components (for example SwiftTerm, Cursor SDK bridge, optional Codex binary) remain under their own licenses; see notices in the app bundle and paths such as `crates/cursor-sdk/bridge-contract/` and `assets/codex/` where applicable.