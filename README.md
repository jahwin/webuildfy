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
