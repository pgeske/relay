import { afterEach, expect, test } from "bun:test";
import { appendFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { SessionStatus } from "../server/sessions.ts";
import { changeSessionModel } from "./modelSwitch.ts";
import { releaseSession, tryReserveSession } from "./serve.ts";

const handoff = { type: "compaction", method: "handoff", id: "fresh", summary: "Next steps" };
const target = { model: "acme/new", thinkingLevel: "auto" };
let dir: string;
afterEach(() => rmSync(dir, { recursive: true, force: true }));

function session() {
  dir = mkdtempSync(join(tmpdir(), "relay-switch-"));
  const file = join(dir, "session.jsonl");
  function append(entry: object) { appendFileSync(file, JSON.stringify(entry) + "\n"); }
  append({ type: "model_change", id: "old", model: "acme/old" });
  append({ ...handoff, id: "earlier" });
  let time = 0;
  const commands: string[] = [];
  const io = {
    resume: async () => "%7",
    status: async (): Promise<SessionStatus> => "idle",
    send: async (id: string, command: string) => {
      expect(id).toBe("%7");
      commands.push(command);
    },
    now: () => time,
    wait: async () => { time += 1_000; },
  };
  function change(model = target.model, pane?: string) {
    return changeSessionModel(file, pane, "acme/old", { ...target, model }, () => {}, io);
  }
  return { change, file, commands, append, io };
}

test("a resumed session must finish a new handoff before the switch; wait for both model and effort", async () => {
  const { io, change, file, commands, append } = session();
  const tick = io.wait;
  io.wait = async () => {
    await tick();
    expect(tryReserveSession(file)).toBe(false);
    if (io.now() <= 3_000) expect(commands).toEqual(["/handoff"]);
    switch (io.now()) {
      case 1_000: append({ ...handoff, method: "remote" }); break;
      case 2_000: appendFileSync(file, JSON.stringify(handoff)); break;
      case 3_000: appendFileSync(file, "\n"); break;
      case 4_000: append({ type: "model_change", model: target.model, id: "selected" }); break;
      case 5_000: append({ type: "thinking_level_change", thinkingLevel: "high", configured: "auto" }); break;
    }
  };
  await change();
  expect(commands).toEqual(["/handoff", "/switch acme/new:auto"]);
  expect(io.now()).toBe(5_000);
});

test("failed handoff never switches on an older summary and releases the reservation", async () => {
  const { change, file, commands } = session();
  await expect(change()).rejects.toThrow("No handoff confirmed");
  expect(commands).toEqual(["/handoff"]);
  expect(tryReserveSession(file)).toBe(true);
  releaseSession(file);
});

test.each(["working", "asking"] as const)("don't send to a %s session", async (status) => {
  const { change, io, commands } = session();
  io.status = async () => status;
  await expect(change()).rejects.toThrow();
  expect(commands).toEqual([]);
});

test("do not switch if someone continues the conversation during handoff", async () => {
  const { change, io, append, commands } = session();
  io.wait = async () => {
    append(handoff);
    append({ type: "message", id: "new", message: { role: "user", content: "wait" } });
  };
  await expect(change()).rejects.toThrow("conversation changed");
  expect(commands).toEqual(["/handoff"]);
});

test("a switch without confirmation isn't success", async () => {
  const { io, append, change } = session();
  const tick = io.wait;
  io.wait = async () => { await tick(); if (io.now() === 1_000) append(handoff); };
  await expect(change()).rejects.toThrow("Couldn't confirm");
});

test("effort alone skips handoff and picking the same settings twice sends nothing more", async () => {
  const { io, append, change, commands } = session();
  io.wait = async () => { append({ type: "thinking_level_change", configured: "auto" }); };
  await change("acme/old", "%7");
  await change("acme/old", "%7");
  expect(commands).toEqual(["/effort auto"]);
});
