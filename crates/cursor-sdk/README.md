# Cursor Rust runtime

A Rust implementation of Webuildfy's Cursor agent integration, checked against
vendored `@cursor/sdk` **1.0.38** and [the upstream SDK contracts](https://cursor.com/docs/sdk/typescript).
The application has no Node or TypeScript runtime dependency. This remains a
partial port of the overall SDK; the supported surface is listed below.

## Official bridge backend

`Client::launch_with_backend(workspace, key, progress, RuntimeBackend::Bridge)`
uses the unmodified standalone binary from
[Cursor sdk-bridge v1.0.39](https://github.com/cursor/sdk-bridge/tree/v1.0.39).
`Client::launch` continues to use Rust for API compatibility.

The pinned contract, upstream MIT license, release manifest and published
SHA-256 hashes are checked into `bridge-contract/`. Connect JSON is used directly;
no TypeScript runtime, protobuf generator or Node installation is required.
Downloads are staged, verified before extraction, and cached under
`~/.cache/webuildfy/cursor-sdk-bridge/1.0.39/<os>-<arch>/`.
`CURSOR_SDK_BRIDGE_BIN=/absolute/path/to/cursor-sdk-bridge` explicitly overrides
the verified distribution for development. That binary must support `sdk.v1`.

Each client owns a loopback bridge, reads its private token file, verifies Ping
and GetVersion, and authenticates unary and streaming calls. Stderr is drained
without logging discovery tokens. On macOS/Linux a parent-lifetime pipe and
process group clean up the bridge and tools even if the host crashes. Normal
shutdown tries the bridge RPC before bounded process cleanup. Windows has normal
child cleanup but has not been validated for host-crash cleanup.

Images are converted from app paths/base64 into the bridge's nested `SdkImage`
format. PDF/video/audio use the existing host text, preview-image and transcript
conversion; the bridge contract itself carries only text and images (no native
video payload). The host reconnects interrupted streams through ObserveRun,
never uses Send offsets for durable replay, and never resends an accepted bridge
task as a recovery strategy. Stream failures retain upstream status messages.

Rust-specific policies are rejected by the bridge adapter when restrictive;
they cannot be silently ignored. The app explicitly selects native bridge
permissions and retains the separate Rust settings. The original bridge has no
SteerRun or RespondInteraction RPC; these extensions remain Rust-only.
The table below describes the **Rust** backend, not additional bridge features.

Verification:

```sh
cargo test -p cursor-sdk -p webuildfy-agent --lib --bins
swift test --package-path apps/macos --filter CursorRuntimeSettingsTests
AGENT_TEST_RUNTIME=bridge scripts/test-coding-agent-from-db.sh debug
AGENT_TEST_RUNTIME=rust scripts/test-coding-agent-from-db.sh debug
```

The live commands use the locally configured Cursor account and consume API
usage. Set `AGENT_TEST_PROJECT` to a temporary workspace for isolated tests.

## Supported surface

| Area | Implementation |
| --- | --- |
| Workspaces | One primary `local.cwd`, plus `local.dirs`; canonical roots are deduplicated and included in request context. File tools and shell working directories may access outside paths; `outsideCommands` blocks configured commands there (default `rm, mkdir`). Legacy single-element cwd arrays remain accepted. |
| Models | `{id, params: [{id, value}]}` at creation, resume, and send; sent as `RequestedModel` alongside model details. The model catalog determines valid parameter names/values. |
| Tool selection | SDK `tools` and `disallowedTools`, including public/protobuf names and shell/MCP capability groups, are translated into the upstream headers. These filters do not implement an otherwise unavailable tool. |
| Images | `UserMessage.images` supports base64 data with MIME type or HTTP(S) URLs; input is validated and bounded. PNG, JPEG, GIF and WebP bytes become inline `SelectedImage` protobuf messages. Preview captures in the macOS app are sent as image bytes. |
| PDFs, video and audio | Explicit `documents`, `videos`, and `audio` arrays accept base64 or HTTP(S) input with MIME validation. PDFKit extracts text and renders pages; AVFoundation samples timestamped video frames and extracts audio. Audio uses macOS Speech or a configured transcriber. Native video is sent only to Gemini; other vision models receive labelled sampled frames. Cloud prompts receive processed text/images. |
| Transport recovery | Local tasks share a process-wide HTTP connection pool and TLS state, reusing healthy connections between turns and replacing closed connections as needed. Each task still has its own bidi channel and sequence numbers. Connection activity is emitted initially and during recovery. Sequenced RunPoll provides replay deduplication and bounded reconnection. Sequence gaps resume the latest checkpoint with a fresh channel and the same logical run id; completed exec replies are reused by stable exec id. Cloud SSE resumes from the last complete event ID. |
| File tools | Read/write/edit/delete, directory listing, grep and find, classic and Pi reply formats, correlation ids, explicit exec stream close, and run/tool heartbeats. |
| Shell sessions | Foreground execution, background spawn, stdin writes, output snapshots/log files, force-background, process-group termination, and cleanup on agent close. A detached Rust supervisor retains real Unix PTYs across host process exit/relaunch. Stdin, stdout and stderr are terminals; stderr has a separate PTY and capture. Snapshots expose separate streams plus combined output, byte cursors, log paths, PID and exit status. Foreground output events arrive while commands run. Resize is supported. |
| Approvals | `approve`, `deny`, or `ask`; Ask gates local tools before execution. Outside-project command restrictions apply independently and cannot be approved away. All known interaction query/response schemas are available, with structured questions, option selection, free text, approval/rejection, cancellation and single-use responses. The native panel displays action approvals and questions. |
| Agent APIs | Create, resume with updated options, close, reload, get, list/paginate, archive, unarchive, delete and list messages. Closing releases resources and preserves history; delete removes history, events, shell logs and checkpoints. |
| Run APIs | Stable run handles, snapshots, wait, cancel, list/paginate, conversation history, durable events, replay from an exclusive event offset, and `steer(text)`. Steering follows server queued/delivered/rejected acknowledgements; the app has a Steer button for the selected running task. |
| Conversation search | Searches recorded user/assistant conversation text in this workspace's durable store; returns conversation ids, titles, timestamps and snippets. It never substitutes a filesystem search. |
| Usage | Per-run reported token counts through `GetTokenUsage` / `token_usage`. `GetUsage` / `usage` calls Cursor's billed usage endpoint and preserves costs and server usage UUIDs when available. |
| Cloud APIs | `CloudApiClient` REST methods and `CloudAgentHandle` / `CloudRunHandle`: deferred creation on first send, follow-up runs, snapshots, wait/cancel, SSE with event IDs, listing, archive/unarchive/delete, artifact listing/download and billed usage. Downloads do not forward the API key to signed URLs. |

Unknown exec and interaction requests fail explicitly. The protobuf JSON codec is
based on checked-in descriptors generated from the pinned SDK; unknown fields and
conflicting response variants are rejected instead of guessing their meaning.

## API entry points

`AgentHandle` and `RunHandle` provide the local Rust interface. `Client.post_json`
also exposes the `SdkAgentService` methods from `proto/sdk_agent_service.proto`,
plus `GetTokenUsage`, `SearchConversations`, `ListInteractions`,
`RespondInteraction`, `SpawnShellSession`, `ListShellSessions`,
`ReadShellSession`, `WriteShellStdin`, `ResizeShellSession`, `TerminateShellSession`,
and `SteerRun`.

`Client.open_stream` supports `Send` and `ObserveRun`. Artifact listing and
downloading are cloud-only, matching the upstream local runtime. Use
`CloudAgentHandle` or `CloudApiClient` for cloud operations rather than passing
`cloud` options to a local `AgentHandle`.

Approval events carry an `interaction` object with `id`, `runId`, `kind` and
`payload`. Answer via `RespondInteraction` with `requestId` and a `response`:

- Action/approval: `{ "approved": true }` or false with an optional `reason`.
- Questions: additionally supply `answers` containing `questionId`,
  `selectedOptionIds`, and `freeformText`.
- Integration-owned actions: supply `response` containing the exact response
  message for that query's protocol schema. This is validated before delivery.

PR execution, SCM/MCP authentication, VM setup/replacement and other external
integrations require a real host integration result. The runtime rejects or
reports those as unavailable instead of claiming they succeeded. Questions are
handled when Cursor emits them; offering the AskQuestion tool depends on the
selected model/backend. Composer's tested SDK session did not expose that tool,
even with an explicit allowlist.

Billed local usage can be filtered by a server usage UUID, not by the client
`run-...` handle. Use `token_usage(Some(run_id))` for locally recorded counts.
The test account returned HTTP 403 for billed usage; the endpoint is implemented
and covered by contract tests, but access requires account eligibility.

## Remaining differences

The app-owned loopback HTTP MCP preview bridge supports tool discovery, calls,
text/image results, and server-state inspection. Remote MCP servers and subprocess
MCP transports, OS sandboxing, hooks, and custom tools remain unimplemented.
Cloud handles use a separate Rust type and expose cloud SSE events rather than the
local frame wrapper. Unknown requests continue to fail explicitly.

Media processing is explicit, bounded preprocessing, not native audio inference.
The macOS app bundles `webuildfy-media` (PDFKit/AVFoundation) and
`webuildfy-transcribe` (Speech). Audio transcription requires macOS Speech
Recognition authorization and a supported language/codec. Other SDK hosts can
supply `audio[].transcript`, set `CURSOR_AUDIO_TRANSCRIBER` to an executable that
accepts an audio path and prints UTF-8 text, and set `CURSOR_MEDIA_PROCESSOR` to a
processor accepting `(path, mimeType)` and emitting JSON with `text`, `images`,
and optional `audio`. Missing processors and unsupported formats fail explicitly.
PDFs are limited to 20 pages; video to 10 minutes and 12 sampled frames; each input
is limited to 40 MiB, with 30 MiB/20 total page/image previews. Frames are labelled
with timestamps and do not imply inspection of every frame.

Shell PTYs are Unix-only. The supervisor executable must accompany the SDK host
(or be configured via `CURSOR_SHELL_SUPERVISOR`). Background sessions survive SDK
shutdown and application process restart; explicit agent close/delete terminates
them. They do not survive stopping the supervisor or rebooting the computer.
Foreground jobs are cancelled by explicit run cancellation. Network recovery lets
in-flight jobs finish and caches completed replies before resuming; it does not
promise exactly-once execution for model-generated *new* tool calls. Local agent
inference runs themselves do not keep running after the SDK host process exits.

## State

Conversation checkpoints and their referenced blobs are persisted per workspace.
Agent records, run snapshots, event journals and session logs are stored beneath
the same workspace's `catalog/` directory. API keys are not persisted in that
catalog. On macOS the base is
`~/Library/Application Support/com.webuildfy.macos/cursor-sdk/<workspace hash>/`; on other Unix
systems it is `~/.local/state/webuildfy/cursor-sdk/<workspace hash>/`. Override with
`CURSOR_SDK_STATE_DIR`. Record/checkpoint files use mode 0600 and atomic replacement
on Unix. Event journals are append-only.

## Verification

```sh
cargo test --workspace
cargo clippy -p cursor-sdk --all-targets -- -D warnings
```

The tests use upstream-generated wire fixtures, filesystem/process fixtures, and
local HTTP servers; no credentials or paid cloud VMs are needed. Cloud lifecycle,
streaming, pagination/query encoding and signed download authentication are
verified against a mock REST server.

Opt-in live checks use Cursor inference and an isolated temporary workspace:

```sh
./scripts/test-coding-agent-from-db.sh debug
CURSOR_API_KEY=... cargo run -p cursor-sdk --example verify_local
CURSOR_API_KEY=... cargo run -p cursor-sdk --example verify_extended
CURSOR_API_KEY=... cargo run -p cursor-sdk --example verify_billing
CURSOR_API_KEY=... CURSOR_TEST_DISCONNECT_FRAME=3 cargo run -p cursor-sdk --features transport-test-hooks --example verify_recovery
CURSOR_API_KEY=... cargo run -p cursor-sdk --example verify_media -- /path/to/fixture.pdf
```

`verify_extended` checks multiple roots, model parameters, image recognition,
action approvals, background stdin/output, event replay, token counts, search,
archive/unarchive, close/resume and delete. `verify_billing` reports an account
eligibility skip on HTTP 403. Optional `CURSOR_VERIFY_QUESTIONS=1` additionally
requires that the backend expose AskQuestion; this is not supported by the tested
Composer session. Cloud execution has not been tested against a paid VM.

The shell recovery integration test exits its first host without destructors,
then reconnects from a new host and verifies terminal input, resizing, PID
continuity, live output, separate streams and termination. HTTP fault tests cover
lost append acknowledgements, duplicate replay and incomplete cloud events.
Transport fault hooks are excluded from normal application builds.

Development-only schema regeneration requires the existing vendored SDK:

```sh
node scripts/generate-cursor-schema.cjs
node scripts/generate-cursor-wire-fixtures.cjs
```

`CURSOR_SDK_TRACE=1` logs phase timings and protocol field numbers without credentials or raw request
bodies. Upstream internal protobuf endpoints should be rechecked when upgrading.

## Local latency and project context

Each turn starts with rules, skills, Git state, and a compact `projectLayouts`
map. Package manifests, documentation, and common entry files are prioritized.
The map uses ripgrep's ignore rules, excludes dependency/build directories, and
does not follow directory symlinks. It sends names rather than source contents;
the agent still reads relevant code before editing. Without ripgrep, the map
falls back to top-level regular files. Layouts are explicitly partial: up to
256 nodes, 16 KiB of path/name bytes across roots, and depth 12. Each root's
scan has a one-second timeout and a 1 MiB output limit.

Rule discovery, Git state, and layout discovery overlap. Independent Git
queries overlap too, as does authentication with context construction.
Concurrent requests for the same context share one build. The existing
two-second cache lifetime bounds staleness; primary directory and all workspace
roots are included in its key. Source contents are not cached by this map.

Streaming events remain in the replay journal. Only usage, result, or error
events rewrite the durable run snapshot, avoiding an unchanged JSON rewrite and
filesystem sync per text/progress frame. Snapshot replacements remain atomic
and synchronized. Sleeping heartbeat workers wake immediately at completion.
The existing 16-request append pipeline, sequence ordering, retry behavior,
approval checks, and tool cancellation remain in place.

Run the reproducible local benchmark (1,000 source files across 20 packages and
1,000 recorded stream events) without credentials or inference calls:

```sh
cargo test -p cursor-sdk --lib benchmark_context_and_event_recording -- --ignored --nocapture
```

It reports uncached context construction, cached lookup, encoded context size,
and event recording time. These measure local overhead; model inference and
network latency still determine much of the time taken by a real coding task.

On the development Mac, medians of three debug-build runs against `4070984`
using the same benchmark fixture were:

| Measurement | Before | After |
| --- | ---: | ---: |
| Uncached context construction | 91.2 ms | 29.5 ms |
| Record 1,000 progress events | 6,887 ms | 49.1 ms |
| Cached context lookup | 1.49 µs | 3.57 µs |
| Encoded context | 12,340 bytes | 19,152 bytes |

The larger context includes the project map; cached lookup now also coordinates
concurrent builds. Timings vary with disk, project size, and host load.

## Outside-project access and shell tools

The coding agent can read, search, edit files, and run commands outside the
registered project roots when needed for the user's request. Roots still scope
project context, Git discovery, and checkpoints; external edits are not covered
by the project's restore checkpoints.

Settings → Coding Agent → Outside project lists commands **blocked** outside
those roots, regardless of the general approval policy. A blank list keeps
`rm, mkdir`. The executor checks explicit paths (including symlinks), working
directories, common wrappers, shell `-c` scripts, and command substitutions.
Unresolved targets for listed commands are refused; use explicit paths instead.
Direct file deletion also respects `rm`/`unlink`/`delete`. File tools cannot
create outside directories when `mkdir` is listed. Persistent stdin is checked
conservatively because a program may have changed its own working directory.
These are application-level checks, not an OS sandbox: arbitrary scripts and
interpreters are not fully analyzed. The agent is explicitly instructed not to
circumvent restrictions using equivalent operations or other tools.

The desktop agent inherits the terminal's discovered tool paths (including
Homebrew, Cargo, and Node managers). Both foreground and persistent shell
commands use non-interactive `/bin/sh -c` with an augmented PATH; login profiles
cannot replace that PATH on each command. The SDK's discovered ripgrep directory
is included, including a bundled ripgrep or `CURSOR_RIPGREP_PATH`. Persistent
commands also apply PATH after startup for compatibility with an already-running
older supervisor. Missing ripgrep is reported in model context with grep/find
fallback guidance; the runtime does not install software automatically.

Context reports the actual execution shell, OS, and architecture, and explains
macOS/BSD command differences rather than advertising the user's login shell
while running a different one. `tests/outside_shell.rs` exercises a minimal GUI
PATH, external cwd, blocked external deletion, and permitted project commands
through real PTY sessions without inference calls.
