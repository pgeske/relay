import { expect, test } from "bun:test";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Pane } from "../tmux.ts";
import { parsePaneTitle, readPaneState, recentSessionModel } from "./sessions.ts";

test("parsePaneTitle reads omp's idle, asking, and working markers", () => {
  expect(parsePaneTitle("π > Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "idle" });
  expect(parsePaneTitle("π ! Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "asking" });
  // Braille, pulse, line, and static-working `:` spinners are working.
  expect(parsePaneTitle("π ⠋ Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "working" });
  expect(parsePaneTitle("π ⠹ 󱚤 ACME: Speed up deploy", "/tmp")).toEqual({ title: "󱚤 ACME: Speed up deploy", status: "working" });
  expect(parsePaneTitle("π ◑ Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "working" });
  expect(parsePaneTitle("π / Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "working" });
  expect(parsePaneTitle("π : Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "working" });
});

test("parsePaneTitle treats status-disabled, unknown, and non-omp titles as idle, never working", () => {
  // omp status-disabled format: `π: <title>` (colon attached to π)
  expect(parsePaneTitle("π: Cache rollout", "/tmp")).toEqual({ title: "Cache rollout", status: "idle" });
  // Non-omp title (e.g. shell before omp sets its title)
  expect(parsePaneTitle("zsh", "/tmp")).toEqual({ title: "zsh", status: "idle" });
  // Unknown prefix after `π ` must not look like an active spinner
  expect(parsePaneTitle("π ? Cache rollout", "/tmp")).toEqual({ title: "? Cache rollout", status: "idle" });
  expect(parsePaneTitle("π", "/tmp")).toEqual({ title: "", status: "idle" });
  // Unnamed session (title equals basename of cwd) comes back empty
  expect(parsePaneTitle("π > relay", "/Users/dev/relay")).toEqual({ title: "", status: "idle" });
  expect(parsePaneTitle("π ! relay", "/Users/dev/relay")).toEqual({ title: "", status: "asking" });
});

function sessionLog(entries: object[]): string {
  const file = join(mkdtempSync(join(tmpdir(), "relay-sessions-")), "session.jsonl");
  writeFileSync(file, entries.map((entry) => `${JSON.stringify(entry)}\n`).join(""));
  return file;
}

test("the row tracks assistant fallbacks, then a switch before the next reply", () => {
  const file = sessionLog([
    { type: "model_change", model: "acme/old" },
    { type: "message", message: { role: "assistant", provider: "acme", model: "fallback" } },
    { type: "title_change" },
  ]);
  expect(recentSessionModel(file)).toBe("acme/fallback");
  writeFileSync(file, '{"type":"model_change","model":"acme/new"}\n', { flag: "a" });
  expect(recentSessionModel(file)).toBe("acme/new");
});

const workingPane = { title: "π ⠋ Fix login", cwd: "/tmp" } as Pane;
const toolCall = { type: "message", message: { role: "assistant", stopReason: "toolUse", content: [{ type: "toolCall", name: "bash" }] } };
const toolResult = { type: "message", message: { role: "toolResult", content: [{ type: "text", text: "backgrounded as bg_1" }] } };
const answer = { type: "message", message: { role: "assistant", stopReason: "stop", content: [{ type: "text", text: "Quit WoW, then I'll finish." }] } };

test("readPaneState counts a spinner after the agent's final answer as idle (waiting on a background job)", () => {
  // Usage and title bookkeeping after the answer doesn't mean it started working again.
  const file = sessionLog([toolCall, toolResult, answer, { type: "model_usage" }, { type: "title_change" }]);
  expect(readPaneState(workingPane, file)).toEqual({ title: "Fix login", status: "idle" });
});

test("readPaneState keeps a spinner as working mid-turn", () => {
  const mid = [
    [answer, { type: "message", message: { role: "user", content: "go on" } }],
    [answer, { type: "message", message: { role: "user", content: "go on" } }, toolCall],
    [toolCall, toolResult],
    // A background job's result arrived, and the agent picks it up.
    [answer, { type: "custom_message", customType: "async-result" }],
  ];
  for (const entries of mid) expect(readPaneState(workingPane, sessionLog(entries)).status).toBe("working");
  expect(readPaneState(workingPane, "/nonexistent/session.jsonl").status).toBe("working");
});

test("readPaneState finds the final answer behind long lines that span read chunks", () => {
  const longAnswer = { ...answer, message: { ...answer.message, content: [{ type: "text", text: "x".repeat(200_000) }] } };
  const longResult = { ...toolResult, message: { ...toolResult.message, content: [{ type: "text", text: "y".repeat(150_000) }] } };
  expect(readPaneState(workingPane, sessionLog([toolCall, longResult, longAnswer, { type: "model_usage" }])).status).toBe("idle");
  expect(readPaneState(workingPane, sessionLog([answer, toolCall, longResult])).status).toBe("working");
});
