# Codex integration

Webuildfy adds OpenAI Codex alongside the existing Cursor engines. Select
**Settings → Coding Agent → Coding engine → OpenAI Codex**, sign in with ChatGPT,
then save the settings. Browser and device-code sign-in are supported. No OpenAI
API key is used. Eligible ChatGPT plans and their normal usage limits apply.

## Architecture and verified sources

This crate is a Webuildfy Rust adapter, not an official OpenAI Rust SDK. It launches
the official **native Rust Codex CLI** as `codex app-server --listen stdio://` and
speaks the documented v2 JSON protocol over private local pipes. There is no local
HTTP listener for agent traffic. Codex's browser login owns its OAuth callback.
Codex itself still connects to OpenAI for authentication and inference.

Source inspected: [openai/codex at
67f0994b532b8740f14b5b738af7b7b2a915b1d6](https://github.com/openai/codex/tree/67f0994b532b8740f14b5b738af7b7b2a915b1d6),
including `codex-rs/core`, `login`, `app-server`, and `app-server-protocol`.
The internal crates inherit a large, changing Rust 2024 workspace, private crate
dependencies, workspace patches, and the upstream toolchain. Direct embedding
would couple this app's build and authentication to those internal interfaces.
The application server is the supported product integration boundary and keeps
that implementation inside the official executable.

Protocol reference: [official App Server documentation](https://learn.chatgpt.com/docs/app-server).
Wire fields were checked against `protocol/v2/{account,thread,turn,item,permissions}.rs`.
The native smoke tests were run with `codex-cli 0.166.0-alpha.5.1`; they also pass
with an independently copied and signed binary. Validate the intended Codex
release using these tests before distributing a new binary.

## Executable discovery and distribution

The host looks for Codex in this order:

1. The optional absolute executable path in Coding Agent settings.
2. `WEBUILDFY_CODEX_BIN`, if supplied to the application process.
3. A `codex` executable beside `webuildfy-agent` (the bundled sidecar).
4. `codex` on the user's tool search path. GUI launches reuse the application's
   existing terminal environment discovery.

Install a native CLI from the [official Codex repository/releases](https://github.com/openai/codex).
For example, the official macOS installation supports `brew install --cask codex`.
No Node.js, JavaScript, or Python runtime is added by this integration.
An absent/incompatible binary produces a visible settings error; there is no
silent fallback to an API key or to a different coding provider.

To ship Codex inside Webuildfy, supply a reviewed native macOS binary:

```bash
WEBUILDFY_CODEX_BIN=/absolute/path/to/native/codex ./scripts/build-macos-app.sh
```

`scripts/bundle-codex.sh` checks that this is an executable Mach-O, copies it beside
the coding host, signs the copy for local development, and verifies `--version`.
The app build includes the upstream license and notice in `Resources/CodexNotices`.
The app/DMG signing steps include the Codex executable. To build Codex from source,
check out the upstream revision you intend to ship and use its pinned toolchain
and native CLI build instructions; the internal crates are not dependencies of
this workspace. The packaged executable, its signing, and upstream release
selection remain the distributor's responsibility.

## Authentication and persistence

The child is forced to ChatGPT login and the OpenAI provider. API-key/token
environment overrides are removed from the child process. Authentication uses
`account/read`, `account/login/start` (`chatgpt` or `chatgptDeviceCode`),
`account/login/cancel`, and `account/logout`. The host forwards login completion,
account changes, and rate-limit notifications to the settings UI. The UI rereads
the account rather than treating a queued notification as proof of sign-in.
`account/rateLimits/read` supplies the usage display; missing limits stay unknown.

The default `CODEX_HOME` is:

```text
~/Library/Application Support/com.webuildfy.macos/codex
```

It is created with owner-only directory permissions. Codex owns credential
storage, refresh, login callbacks, and logout inside this home. Webuildfy's
settings database receives no OAuth tokens. Logging out affects Webuildfy's
Codex account, independently of the user's ordinary Codex CLI/app home.
The library lets a Rust caller choose a different absolute home.

Webuildfy stores only a canonical workspace path and Codex thread ID in a separate
`.codex.json` conversation index under `coding-agents`. Codex persists the actual
thread history. Resume verifies the saved workspace before applying settings.
Cursor conversation files retain their existing names. Reset starts a fresh
Codex conversation and retains Codex's previous durable history.

## Rust API

```rust,no_run
use webuildfy_codex_sdk::{CodexAgent, CodexConfig};

# async fn example() -> Result<(), Box<dyn std::error::Error>> {
let agent = CodexAgent::new(CodexConfig::default()).await?;
let account = agent.auth_status(true).await?;
if !account.authenticated {
    let login = agent.login_with_chatgpt(false).await?;
    // Open login.auth_url and observe agent.account_events() for completion.
    // Do not send a prompt until login has succeeded.
    println!("{}", login.auth_url.unwrap_or_default());
    agent.shutdown().await;
    return Ok(());
}
let session = agent.create_session("/absolute/workspace", &[]).await?;
let response = session.run("Describe this project without editing files").await?;
println!("{}", response.text);
agent.shutdown().await;
# Ok(())
# }
```

Other operations include `resume_session`, paginated `list_sessions`, `models`,
`rate_limits`, `logout`, `cancel_login`, `run_stream`, `cancel`, and `steer`.
`CodexSession::close` unsubscribes an idle session so Codex can unload it while
retaining its durable history. The host releases completed parallel sessions
and idle project sessions through this method.
`run_stream` takes prompt text and optional native image paths and returns an
asynchronous stream with `recv().await`. Subscribe to `account_events` before
starting login to observe fast completion. The runnable example handles that:

```bash
cargo run -p webuildfy-codex-sdk --example chat -- /absolute/workspace "Describe this project"
```

The noninteractive `run` convenience method and example decline approvals.
Webuildfy's real task integration instead displays approval and question cards,
then sends the user's response using the original server request ID.

## Existing workflow and permissions

The existing host commands, Swift client, task UI, voice-to-task entry point,
plan workflows, attachments, preview URL context, steering, stop, fresh
conversation, and checkpoint review use the selected engine. Codex events map to
the same progress and completion events as Cursor. Parallel tasks receive
separate sessions when the primary conversation is busy. Session ownership,
approval request IDs, and cancellation remain associated with the project/run.

Codex-specific model, reasoning effort, sandbox mode, timeout, and executable
settings are separate from the preserved Cursor settings. Codex supports
`workspace-write` or `read-only`; it always uses `on-request` approvals. Workspace
write roots are canonical project folders, network access starts restricted, and
temporary-directory write exemptions are disabled. Command, file-change, and
additional-permission requests appear in existing approval cards. Extra
permissions are granted only for the current turn. Questions use the existing
question card. Unknown server requests receive an explicit unsupported-request
error and are never automatically approved. The existing post-task checkpoint
review is separate from Codex's native execution approvals.

Stop interrupts the requested active turn without terminating unrelated runs.
Changing engine, account, or Codex configuration is blocked while tasks run.
EOF, malformed/oversized messages, protocol failures, and unexpected process
exit fail pending requests and streams. The next idle request can restart Codex
and resume durable history. Prompts are never automatically replayed after an
ambiguous disconnect. Dropping an active stream interrupts and drains the turn;
if cancellation cannot be confirmed, it shuts down the process. A turn timeout
interrupts and shuts down the shared process to enforce cleanup, explicitly
failing any other tasks in that process. The local process group is cleaned up
when the host shuts down.

## Limitations

- A successful sign-in or model listing is not an entitlement check. Model access
  and available usage are enforced by Codex/OpenAI during requests.
- Browser login and subscription-backed inference require a user account. The
  automated tests do not perform a real user's OAuth login or paid inference.
- Images use native `localImage` inputs. Other prepared media/file context follows
  the app's existing local-file and text preparation path; this adapter does not
  invent native Codex audio/video input types.
- Arbitrary client tools and MCP elicitation forms are not implemented. Unsupported
  server requests, including approvals for unowned child threads, are rejected.
- The integration targets this trusted local macOS application. It is not a
  hosted multi-user subscription proxy.

## Verification

```bash
cargo fmt -p webuildfy-codex-sdk --check
rustfmt --edition 2021 --check crates/agent/src/codex.rs crates/agent/tests/codex_host.rs
cargo check --workspace
cargo test --workspace -- --test-threads=1
cargo clippy -p webuildfy-codex-sdk --all-targets -- -D warnings
cargo clippy --workspace --all-targets
swift test --package-path apps/macos
```

Native tests are opt-in and use an isolated signed-out home, with no inference:

```bash
export WEBUILDFY_CODEX_BIN=/absolute/path/to/native/codex
cargo test -p webuildfy-codex-sdk installed_codex_handshake_and_isolated_home_survive_restart -- --ignored
cargo test -p webuildfy-agent --test codex_host -- --ignored
```

Unit tests mock the local protocol boundary and cover managed login/device-code
flows, auth state after reconnect, thread creation/resume, workspace validation,
follow-up turns, early/batched streaming, concurrent sessions, approvals,
cancellation, timeouts, usage errors, and transport failures. Swift tests cover
settings migration, preservation of Cursor configuration, managed login fields,
and account/limit display parsing. Existing workspace formatting and Clippy
warnings are reported separately from checks on the added Codex code.
The existing Cursor startup and action-readiness tests exhibited intermittent
failures in parallel workspace runs; the full workspace passed when serialized.
