import { expect, test } from "bun:test";
import type { ConversationTurn } from "../server/messages.ts";
import { parseTitle, parseTitleDecision, provisionalTitle, refineTaskTitles, renderTitleTranscript } from "./autoTitle.ts";
import { openBoardStore } from "./store.ts";
import {
  createTask,
  getTask,
  linkPr,
  linkSession,
  placeTasks,
  renameTask,
  retitleTask,
  taskEvents,
  taskWorkstreams,
} from "./taskStore.ts";

test("a model's title is read without the quotes, label, or period it may add", () => {
  expect(parseTitle('"Retry failed uploads."')).toBe("Retry failed uploads");
  expect(parseTitle("\nTitle: **Fix login timeout in staging**\n")).toBe("Fix login timeout in staging");
  expect(parseTitle("  \n ")).toBeNull();
});

test("the stand-in title skips leading URLs and trims long lines", () => {
  expect(provisionalTitle("\n  fix the flaky   upload test\nit fails on main too")).toBe("fix the flaky upload test");
  expect(provisionalTitle("https://chat.example.com/archives/C123/p999 Please unblock Sam here")).toBe("Please unblock Sam here");
  expect(provisionalTitle("https://chat.example.com/archives/C123/p999")).toBe("https://chat.example.com/archives/C123/p999");
  const long = provisionalTitle("a".repeat(200));
  expect(long.length).toBe(72);
  expect(long.endsWith("…")).toBe(true);
});

test("relay's title replaces only the expected unlocked title and leaves updatedAt alone", () => {
  const db = openBoardStore(":memory:");
  const createdAt = "2026-11-09T10:00:00Z";
  const task = createTask(db, { title: "can you fix the", details: "can you fix the upload test", stage: "idea", status: null, approvePlan: true, cwd: null, at: createdAt });
  expect(retitleTask(db, task.id, "something else", "Fix the upload test")).toBe(false);
  expect(retitleTask(db, task.id, "can you fix the", "Fix the upload test")).toBe(true);
  expect(getTask(db, task.id)).toMatchObject({ title: "Fix the upload test", updatedAt: createdAt });

  renameTask(db, task.id, "Pinned manual title", "2026-11-09T10:05:00Z", { lock: true });
  expect(getTask(db, task.id)?.titleLocked).toBe(true);
  expect(retitleTask(db, task.id, "Pinned manual title", "Auto overwrite")).toBe(false);
  expect(getTask(db, task.id)?.title).toBe("Pinned manual title");
  db.close();
});

test("parseTitleDecision handles keep, still_vague, update, same-title no-op, and bad replies", () => {
  expect(parseTitleDecision('{"keep": true}', "Fix billing retries")).toEqual({ keep: true, settled: true });
  expect(parseTitleDecision('{"keep": true, "still_vague": true}', "Unblock Sam")).toEqual({ keep: true, settled: false });
  expect(parseTitleDecision('```json\n{"keep": false, "title": "Fix local dev auth allowlist for Sam."}\n```', "Unblock Sam")).toEqual({
    keep: false,
    title: "Fix local dev auth allowlist for Sam",
    settled: true,
  });
  expect(parseTitleDecision('{"keep": false, "title": "Investigate Sam\'s deploy blocker", "still_vague": true}', "Unblock Sam")).toEqual({
    keep: false,
    title: "Investigate Sam's deploy blocker",
    settled: false,
  });
  expect(parseTitleDecision('{"keep": false, "title": "Fix billing retries"}', "Fix billing retries")).toEqual({ keep: true, settled: true });
  expect(parseTitleDecision("not json", "Unblock Sam")).toBeNull();
  expect(parseTitleDecision('{"keep": false, "title": "   "}', "Unblock Sam")).toBeNull();
});

test("renderTitleTranscript keeps only the start of long sessions so later tangents don't rewrite the title", () => {
  const short: ConversationTurn[] = [
    { role: "user", text: "Unblock Sam" },
    { role: "assistant", text: "Local dev auth is missing the staging allowlist." },
  ];
  expect(renderTitleTranscript(short)).toBe("USER: Unblock Sam\nAGENT: Local dev auth is missing the staging allowlist.");

  const long: ConversationTurn[] = Array.from({ length: 20 }, (_, i) => ({
    role: i % 2 === 0 ? "user" : "assistant",
    text: `turn-${i} ${"x".repeat(800)}`,
  }));
  const rendered = renderTitleTranscript(long);
  expect(rendered).toContain("USER: turn-0 ");
  expect(rendered).toContain("… (later turns omitted) …");
  expect(rendered).not.toContain("turn-19 ");
});

test("refineTaskTitles upgrades vague titles from session context, clears empty workstreams, and stays quiet when unchanged", async () => {
  const db = openBoardStore(":memory:");
  const at = "2026-11-10T10:00:00.000Z";
  const task = createTask(db, {
    title: "Unblock Sam and root-cause the issue",
    details: "https://chat.example.com/p123 Please unblock Sam here",
    stage: "doing",
    status: "PR #42 waiting on freeze",
    approvePlan: false,
    cwd: null,
    at,
  });
  linkSession(db, task.id, "/tmp/sam.jsonl", at);
  linkPr(db, "acme/api", 42, task.id, at);
  placeTasks(db, new Map([[task.id, null]]), at);

  const prompts: string[] = [];
  const ask = async (prompt: string) => {
    prompts.push(prompt);
    return JSON.stringify({ keep: false, title: "Fix local dev auth allowlist blocking Sam" });
  };
  const deps = {
    readText: async () => [
      { role: "user" as const, text: "https://chat.example.com/p123 Please unblock Sam" },
      { role: "assistant" as const, text: "Local dev auth is missing the staging allowlist; opened acme/api#42." },
    ],
    statSize: async () => 2048,
    workingSessions: async () => new Set<string>(),
  };

  await refineTaskTitles(db, ask, new Date("2026-11-10T10:05:00.000Z"), deps);
  expect(prompts).toHaveLength(1);
  expect(prompts[0]).toContain("acme/api#42");
  expect(prompts[0]).toContain("Local dev auth is missing the staging allowlist");
  // Transient status is omitted when details/transcript are present so tangents don't skew title review.
  expect(prompts[0]).not.toContain("PR #42 waiting on freeze");
  expect(getTask(db, task.id)).toMatchObject({ title: "Fix local dev auth allowlist blocking Sam", updatedAt: at });
  expect(taskEvents(db).get(task.id)?.[0]).toMatchObject({ kind: "retitled", text: "Fix local dev auth allowlist blocking Sam", auto: true });
  // Previously ungrouped (null) task is cleared so grouping can place it now.
  expect(taskWorkstreams(db).has(task.id)).toBe(false);

  // Once settled, even later session growth from a side tangent triggers zero model calls.
  await refineTaskTitles(db, ask, new Date("2026-11-10T10:20:00.000Z"), {
    ...deps,
    statSize: async () => 64_000,
    readText: async () => [
      { role: "user", text: "https://chat.example.com/p123 Please unblock Sam" },
      { role: "assistant", text: "Local dev auth is missing the staging allowlist; opened acme/api#42." },
      { role: "user", text: "Side tangent: switch my editor theme to dark mode" },
      { role: "assistant", text: "Done — switched your editor theme to dark mode." },
    ],
  });
  expect(prompts).toHaveLength(1);
  expect(getTask(db, task.id)?.title).toBe("Fix local dev auth allowlist blocking Sam");
  db.close();
});

test("refineTaskTitles waits for an assistant reply on turn 1, respects cooldown while working, and skips locked or done tasks", async () => {
  const db = openBoardStore(":memory:");
  const createdAt = "2026-11-10T10:00:00.000Z";
  const fresh = createTask(db, {
    title: "Help Alex with his request",
    details: "https://chat.example.com/p456 Help Alex",
    stage: "research",
    status: null,
    approvePlan: false,
    cwd: null,
    at: createdAt,
  });
  linkSession(db, fresh.id, "/tmp/alex.jsonl", createdAt);

  const locked = createTask(db, {
    title: "Help someone",
    details: "help someone",
    stage: "doing",
    status: "Working",
    approvePlan: false,
    cwd: null,
    at: createdAt,
  });
  renameTask(db, locked.id, "My exact title", createdAt, { lock: true });

  const done = createTask(db, {
    title: "Review PR",
    details: "review pr",
    stage: "done",
    status: "Approved billing#9",
    approvePlan: false,
    cwd: null,
    at: createdAt,
  });
  expect(done.stage).toBe("done");

  let calls = 0;
  const stillVagueAsk = async () => {
    calls++;
    return JSON.stringify({ keep: true, still_vague: true });
  };

  // Turn 1 before assistant has replied: skip without calling the model or recording a review.
  await refineTaskTitles(db, stillVagueAsk, new Date("2026-11-10T10:00:20.000Z"), {
    readText: async () => [{ role: "user", text: "Help Alex" }],
    statSize: async () => 500,
    workingSessions: async () => new Set(["/tmp/alex.jsonl"]),
  });
  expect(calls).toBe(0);

  // Assistant replies while working, but hasn't uncovered the concrete subject yet: stays unsettled.
  await refineTaskTitles(db, stillVagueAsk, new Date("2026-11-10T10:00:40.000Z"), {
    readText: async () => [
      { role: "user", text: "Help Alex" },
      { role: "assistant", text: "Checking Alex's thread now." },
    ],
    statSize: async () => 1500,
    workingSessions: async () => new Set(["/tmp/alex.jsonl"]),
  });
  expect(calls).toBe(1);
  expect(getTask(db, fresh.id)?.title).toBe("Help Alex with his request");

  // Session grows 30s later while still working: inside 2m working cooldown, so skipped.
  await refineTaskTitles(db, stillVagueAsk, new Date("2026-11-10T10:01:10.000Z"), {
    readText: async () => [
      { role: "user", text: "Help Alex" },
      { role: "assistant", text: "Alex needs cache config deployed to EU staging." },
    ],
    statSize: async () => 3000,
    workingSessions: async () => new Set(["/tmp/alex.jsonl"]),
  });
  expect(calls).toBe(1);

  // Session stops 30s after review: past 15s idle settle, so re-checked and upgraded to a settled title.
  const concreteAsk = async () => {
    calls++;
    return JSON.stringify({ keep: false, title: "Deploy cache config to EU staging for Alex" });
  };
  await refineTaskTitles(db, concreteAsk, new Date("2026-11-10T10:01:10.000Z"), {
    readText: async () => [
      { role: "user", text: "Help Alex" },
      { role: "assistant", text: "Alex needs cache config deployed to EU staging." },
    ],
    statSize: async () => 3000,
    workingSessions: async () => new Set(),
  });
  expect(calls).toBe(2);
  expect(getTask(db, fresh.id)?.title).toBe("Deploy cache config to EU staging for Alex");

  // Once settled, further session growth never re-triggers title review.
  await refineTaskTitles(db, concreteAsk, new Date("2026-11-10T10:10:00.000Z"), {
    readText: async () => [
      { role: "user", text: "Help Alex" },
      { role: "assistant", text: "Alex needs cache config deployed to EU staging." },
      { role: "user", text: "By the way, fix my shell alias" },
    ],
    statSize: async () => 9000,
    workingSessions: async () => new Set(),
  });
  expect(calls).toBe(2);
  expect(getTask(db, locked.id)?.title).toBe("My exact title");
  expect(getTask(db, done.id)?.title).toBe("Review PR");
  db.close();
});

test("refineTaskTitles recovers a stuck provisional title on an idea after the initial naming grace period", async () => {
  const db = openBoardStore(":memory:");
  const details = "I want to check on the status of the search indexing migration for staging";
  const standIn = provisionalTitle(details);
  const task = createTask(db, {
    title: standIn,
    details,
    stage: "idea",
    status: null,
    approvePlan: true,
    cwd: null,
    at: "2026-11-10T10:00:00.000Z",
  });

  let calls = 0;
  const ask = async () => {
    calls++;
    return JSON.stringify({ keep: false, title: "Check staging search indexing migration status" });
  };
  const deps = { readText: async () => [], statSize: async () => 0, workingSessions: async () => new Set<string>() };

  // Within 60s grace period: let initial nameTask finish first.
  await refineTaskTitles(db, ask, new Date("2026-11-10T10:00:30.000Z"), deps);
  expect(calls).toBe(0);

  // Past 60s and still provisional: recover the title.
  await refineTaskTitles(db, ask, new Date("2026-11-10T10:01:30.000Z"), deps);
  expect(calls).toBe(1);
  expect(getTask(db, task.id)?.title).toBe("Check staging search indexing migration status");
  db.close();
});
