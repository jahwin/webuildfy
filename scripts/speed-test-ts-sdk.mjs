#!/usr/bin/env node
// Time @cursor/sdk local Agent.create / send / send+image against the vendored SDK.
import { createRequire } from "node:module";
import { mkdtempSync, rmSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { performance } from "node:perf_hooks";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const sdkRoot =
  process.env.CURSOR_SDK_ROOT || join(root, "sdk/vendor/@cursor/sdk");
const require = createRequire(pathToFileURL(join(sdkRoot, "package.json")));
const { Agent } = require(sdkRoot);

const apiKey = process.env.CURSOR_API_KEY;
if (!apiKey) {
  console.error("CURSOR_API_KEY is required");
  process.exit(1);
}
const model = process.env.CURSOR_MODEL?.trim() || "composer-2.5";
const workspace = mkdtempSync(join(tmpdir(), "cursor-ts-speed-"));
const image = readFileSync(
  join(root, "crates/cursor-sdk/tests/fixtures/red-blue.png"),
).toString("base64");

function ms(start) {
  return (performance.now() - start).toFixed(0);
}

async function timeSend(agent, payload, label) {
  const started = performance.now();
  const run = await agent.send(payload);
  const openMs = performance.now() - started;
  let firstEventMs;
  let firstModelMs;
  for await (const event of run.stream()) {
    const elapsed = performance.now() - started;
    if (firstEventMs === undefined) firstEventMs = elapsed;
    if (
      firstModelMs === undefined &&
      ["assistant", "thinking", "tool_call", "status"].includes(event.type)
    ) {
      firstModelMs = elapsed;
    }
  }
  await run.wait();
  console.log(
    `${label}: open=${openMs.toFixed(0)}ms first_event=${(firstEventMs ?? 0).toFixed(0)}ms first_model=${
      firstModelMs === undefined ? "n/a" : firstModelMs.toFixed(0) + "ms"
    } finished=${ms(started)}ms`,
  );
}

const created = performance.now();
const agent = await Agent.create({
  apiKey,
  model: { id: model },
  local: { cwd: workspace },
});
console.log(`create_agent: ${ms(created)}ms (${agent.agentId})`);

const prompt = "Reply with exactly the single word PONG. Do not use tools.";
await timeSend(agent, prompt, "send_text_1");
await timeSend(agent, prompt, "send_text_2");
await timeSend(
  agent,
  {
    text: "Reply with exactly the single word IMAGE. Do not use tools.",
    images: [{ data: image }],
  },
  "send_image",
);

await agent[Symbol.asyncDispose]?.();
rmSync(workspace, { recursive: true, force: true });
