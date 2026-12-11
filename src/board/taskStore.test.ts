import { Database } from "bun:sqlite";
import { expect, test } from "bun:test";
import { reviewStep } from "./prReview.ts";
import { openBoardStore } from "./store.ts";
import {
  approvePlan,
  bumpTask,
  changeDependency,
  createTask,
  createTaskTables,
  deleteTask,
  finishTask,
  getTask,
  linkSession,
  linkSessionPrs,
  listTasks,
  pauseTask,
  recordPlan,
  reportTask,
  resumeTask,
  saveWaitKinds,
  sendBack,
  taskEvents,
  taskPrs,
  taskRelations,
  updateTask,
  waitKinds,
  type NewTask,
} from "./taskStore.ts";

const base: NewTask = { title: "Roll out the cache", details: null, stage: "research", status: null, approvePlan: true, cwd: null, at: "2026-11-04T10:00:00Z" };

const pr = "https://github.com/acme/widgets/pull/3";
const head = "a".repeat(40);

test("the first review check waits for a brief without binding a commit or accepting a verdict", () => {
  const db = openBoardStore(":memory:");
  const task = createTask(db, { ...base, reviewLink: pr });
  const { id } = task;
  expect(() => reviewStep(db, id, pr + "4", head, "check")).toThrow("requested PR");
  const initial = reviewStep(db, id, pr, head, "check");
  expect(initial).toStartWith("WAIT:");
  expect(initial).toContain("--summary -");
  expect(initial).toContain("No GitHub or Slack writes");
  expect(() => reviewStep(db, id, pr, head, "passed")).toThrow("--summary");
  expect(() => reviewStep(db, id, pr, head, "blockers")).toThrow("--summary");
  expect(getTask(db, id)).toEqual(task);

  reviewStep(db, id, pr, head, { intent: "A faster lookup" });
  expect(reviewStep(db, id, pr, head, "check")).toStartWith("WAIT: independent review incomplete");
  expect(reviewStep(db, id, pr, head, "passed")).toStartWith("WAIT: review passed");
  db.close();
});

for (const userFirst of [true, false]) {
  test(`a review requires both decisions (${userFirst ? "user" : "reviewer"} first) on the same revision`, () => {
    const db = openBoardStore(":memory:");
    const { id } = createTask(db, { ...base, reviewLink: pr });
    expect(updateTask(db, id, { approvePlan: false, at: base.at }).approvePlan).toBeTrue();
    expect(() => reviewStep(db, id, pr + "4", head, { intent: "Other" })).toThrow("requested PR");
    reviewStep(db, id, pr, head, { intent: "A faster lookup" });
    const revision = getTask(db, id)!.planAt!;
    if (userFirst) expect(approvePlan(db, id, revision, base.at)).toBeTrue();
    else expect(reviewStep(db, id, pr, head, "passed")).toStartWith("WAIT");
    expect(reviewStep(db, id, pr, head, "check")).toStartWith("WAIT");
    if (userFirst) reviewStep(db, id, pr, head, "passed");
    else expect(approvePlan(db, id, revision, base.at)).toBeTrue();
    expect(reviewStep(db, id, pr, head, "check")).toStartWith("APPROVE:");
    const next = "b".repeat(40);
    expect(() => reviewStep(db, id, pr, next, "check")).toThrow("stale");
    reviewStep(db, id, pr, next, { intent: "Changed" });
    expect(approvePlan(db, id, revision, base.at)).toBeFalse();
    expect(() => reviewStep(db, id, pr, head, "passed")).toThrow("stale");
    expect(reviewStep(db, id, pr, next, "passed")).toStartWith("WAIT");
    db.close();
  });
}

test("blockers override intent and cannot be turned into a stamp", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, { ...base, reviewLink: "https://acme.slack.com/archives/C123/p1234567890123456" });
  reviewStep(db, id, pr, head, { intent: "Change" });
  const revision = getTask(db, id)!.planAt!;
  approvePlan(db, id, revision, base.at);
  expect(reviewStep(db, id, pr, head, "blockers")).toStartWith("FEEDBACK ONLY:");
  expect(reviewStep(db, id, pr, head, "check")).toStartWith("FEEDBACK ONLY:");
  expect(() => reviewStep(db, id, pr + "4", head, "check")).toThrow("stale");
  expect(() => reviewStep(db, id, pr, head, "passed")).toThrow("already recorded");
  expect(getTask(db, id)!.approvePlan).toBeFalse();
  db.close();
});

test("a report without a blocker clears the block, and a block that goes on keeps when it started", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, base);
  reportTask(db, id, { blocked: { on: "others", reason: "Waiting on the storage team" }, at: "2026-11-04T10:05:00Z" });
  const still = reportTask(db, id, { status: "Pinged them again", blocked: { on: "others", reason: "Waiting on the storage team" }, at: "2026-11-04T11:00:00Z" });
  expect(still).toMatchObject({ blockedOn: "others", blockedAt: "2026-11-04T10:05:00Z", status: "Pinged them again" });

  const cleared = reportTask(db, id, { stage: "doing", blocked: null, at: "2026-11-04T12:00:00Z" });
  expect(cleared).toMatchObject({ blockedOn: null, blockedReason: null, blockedAt: null, stage: "doing", status: "Pinged them again" });
});

test("resetWait and bumpTask restart blockedAt and record a bumped event", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, base);
  reportTask(db, id, { blocked: { on: "others", reason: "Waiting on storage team" }, at: "2026-11-04T10:05:00Z" });
  const bumped = reportTask(db, id, { blocked: { on: "others", reason: "Waiting on storage team" }, resetWait: true, at: "2026-11-05T12:00:00Z" });
  expect(bumped).toMatchObject({ blockedOn: "others", blockedAt: "2026-11-05T12:00:00Z" });
  expect(taskEvents(db).get(id)?.[0]).toMatchObject({ kind: "bumped", text: "Waiting on storage team" });

  const bumpedAgain = bumpTask(db, id, "2026-11-06T14:00:00Z");
  expect(bumpedAgain).toMatchObject({ blockedOn: "others", blockedReason: "Waiting on storage team", blockedAt: "2026-11-06T14:00:00Z" });
  expect(taskEvents(db).get(id)?.[0]).toMatchObject({ kind: "bumped", at: "2026-11-06T14:00:00Z" });
});

test("waitKinds stores and prunes cached wait classifications", () => {
  const db = openBoardStore(":memory:");
  saveWaitKinds(db, new Map([["Code freeze until Monday", "hold"], ["Waiting on Sam", "people"]]), "2026-11-01T10:00:00Z", "2026-10-15T00:00:00Z");
  expect(waitKinds(db).get("Code freeze until Monday")).toBe("hold");
  expect(waitKinds(db).get("Waiting on Sam")).toBe("people");
  saveWaitKinds(db, new Map([["Fresh wait", "people"]]), "2026-11-20T10:00:00Z", "2026-11-06T00:00:00Z");
  expect(waitKinds(db).has("Code freeze until Monday")).toBe(false);
  expect(waitKinds(db).get("Fresh wait")).toBe("people");
});

test("a revised plan needs approving again, approving moves an early task on to doing, and only the plan you read gets approved", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, base);
  expect(recordPlan(db, id, "1. Turn it on", "2026-11-04T10:10:00Z")).toMatchObject({ stage: "plan", planApprovedAt: null });
  expect(approvePlan(db, id, "2026-11-04T10:10:00Z", "2026-11-04T10:20:00Z")).toBe(true);
  expect(getTask(db, id)).toMatchObject({ stage: "doing", planApprovedAt: "2026-11-04T10:20:00Z" });

  // Revised mid-way: still doing, but waiting on you again, and approving the plan you read before doesn't count.
  expect(recordPlan(db, id, "1. Turn it on slowly", "2026-11-04T11:00:00Z")).toMatchObject({ stage: "doing", planApprovedAt: null });
  expect(approvePlan(db, id, "2026-11-04T10:10:00Z", "2026-11-04T11:05:00Z")).toBe(false);
  expect(getTask(db, id)?.planApprovedAt).toBeNull();
});

test("a PR joins the task its session was on when it opened it, and keeps it when the session moves on", () => {
  const db = openBoardStore(":memory:");
  const first = createTask(db, base).id;
  const second = createTask(db, { ...base, title: "Clean up the old cache" }).id;
  linkSession(db, first, "/sessions/a.jsonl", "2026-11-04T10:00:00Z");
  db.query("INSERT INTO pr_owners (repo, number, session_file, how, linked_at) VALUES ('acme/api', 1, '/sessions/a.jsonl', 'opened', '2026-11-04T10:30:00Z')").run();
  linkSession(db, second, "/sessions/a.jsonl", "2026-11-04T11:00:00Z");
  db.query("INSERT INTO pr_owners (repo, number, session_file, how, linked_at) VALUES ('acme/api', 2, '/sessions/a.jsonl', 'opened', '2026-11-04T11:30:00Z')").run();
  linkSessionPrs(db, "2026-11-04T12:00:00Z");

  const prs = taskPrs(db);
  expect(prs.get("acme/api#1")?.taskId).toBe(first);
  expect(prs.get("acme/api#2")?.taskId).toBe(second);
});

test("a finished task waits to be checked until it's sent back or the agent reports more work; done keeps its note", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, { ...base, stage: "doing" });
  reportTask(db, id, { blocked: { on: "me", reason: "Which datacenter first?" }, at: "2026-11-04T10:05:00Z" });
  expect(finishTask(db, id, { note: "Rolled out everywhere", status: "All green", at: "2026-11-04T11:00:00Z" })).toMatchObject({
    stage: "doing",
    finishedAt: "2026-11-04T11:00:00Z",
    finishNote: "Rolled out everywhere",
    status: "All green",
    blockedOn: null,
  });

  sendBack(db, id, "2026-11-04T11:10:00Z");
  expect(getTask(db, id)).toMatchObject({ stage: "doing", finishedAt: null });

  finishTask(db, id, { note: "Fixed the last datacenter", at: "2026-11-04T12:00:00Z" });
  expect(reportTask(db, id, { status: "One more thing", blocked: null, at: "2026-11-04T12:05:00Z" }).finishedAt).toBeNull();

  finishTask(db, id, { note: "Really done", at: "2026-11-04T13:00:00Z" });
  expect(reportTask(db, id, { stage: "done", blocked: null, at: "2026-11-04T13:10:00Z" })).toMatchObject({ stage: "done", finishedAt: null, finishNote: "Really done", doneAt: "2026-11-04T13:10:00Z" });
});

test("a pause holds through the agent's reports, and ends when you resume, it delivers, or it ships", () => {
  const db = openBoardStore(":memory:");
  const { id } = createTask(db, { ...base, stage: "doing" });
  pauseTask(db, id, "2026-11-04T10:05:00Z");
  expect(reportTask(db, id, { status: "Still waiting on CI", blocked: { on: "others", reason: "CI" }, at: "2026-11-04T10:10:00Z" }).pausedAt).toBe("2026-11-04T10:05:00Z");

  resumeTask(db, id, "2026-11-04T10:20:00Z");
  expect(getTask(db, id)?.pausedAt).toBeNull();

  pauseTask(db, id, "2026-11-04T10:30:00Z");
  expect(finishTask(db, id, { note: "Done after all", at: "2026-11-04T10:40:00Z" }).pausedAt).toBeNull();

  sendBack(db, id, "2026-11-04T10:45:00Z");
  pauseTask(db, id, "2026-11-04T10:50:00Z");
  expect(reportTask(db, id, { stage: "done", blocked: null, at: "2026-11-04T11:00:00Z" }).pausedAt).toBeNull();
});

test("a board from before tasks were checked gains the columns, keeping its tasks", () => {
  const db = new Database(":memory:");
  db.run(`CREATE TABLE tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, details TEXT, project_id INTEGER, stage TEXT NOT NULL, status TEXT, status_at TEXT,
    blocked_on TEXT, blocked_reason TEXT, blocked_at TEXT, approve_plan INTEGER NOT NULL, plan TEXT, plan_at TEXT, plan_approved_at TEXT, cwd TEXT,
    created_at TEXT NOT NULL, updated_at TEXT NOT NULL, done_at TEXT
  )`);
  db.run("INSERT INTO tasks (title, stage, approve_plan, created_at, updated_at) VALUES ('Old task', 'doing', 1, '2026-11-01T00:00:00Z', '2026-11-01T00:00:00Z')");
  createTaskTables(db);
  expect(finishTask(db, 1, { note: "Done at last", at: "2026-11-04T10:00:00Z" })).toMatchObject({ title: "Old task", finishedAt: "2026-11-04T10:00:00Z", finishNote: "Done at last" });
});

test("a board from before tasks could be in progress lets them be, keeping its tasks and their blocks", () => {
  const db = new Database(":memory:");
  db.run(`CREATE TABLE tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, details TEXT, project_id INTEGER, stage TEXT NOT NULL, status TEXT, status_at TEXT,
    blocked_on TEXT CHECK (blocked_on IN ('me', 'others')), blocked_reason TEXT, blocked_at TEXT, approve_plan INTEGER NOT NULL, plan TEXT, plan_at TEXT,
    plan_approved_at TEXT, cwd TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, done_at TEXT
  )`);
  db.run("INSERT INTO tasks (title, stage, blocked_on, blocked_reason, approve_plan, created_at, updated_at) VALUES ('Old task', 'doing', 'me', 'Which region?', 1, '2026-11-01T00:00:00Z', '2026-11-01T00:00:00Z')");
  createTaskTables(db);
  expect(getTask(db, 1)).toMatchObject({ title: "Old task", blockedOn: "me", blockedReason: "Which region?" });
  const moving = reportTask(db, 1, { blocked: { on: "progress", reason: "Rollout underway" }, at: "2026-11-04T10:00:00Z" });
  expect(moving).toMatchObject({ blockedOn: "progress", blockedReason: "Rollout underway" });
  // Opening it again leaves it alone.
  createTaskTables(db);
  expect(getTask(db, 1)?.blockedOn).toBe("progress");
});

test("a board with the pre-hold blocked_on CHECK migrates to allow hold while keeping existing tasks", () => {
  const db = new Database(":memory:");
  db.run(`CREATE TABLE tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, details TEXT, stage TEXT NOT NULL, status TEXT, status_at TEXT,
    blocked_on TEXT CHECK (blocked_on IN ('me', 'others', 'progress')), blocked_reason TEXT, blocked_at TEXT, approve_plan INTEGER NOT NULL,
    plan TEXT, plan_at TEXT, plan_approved_at TEXT, cwd TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, done_at TEXT
  )`);
  db.run("INSERT INTO tasks (title, stage, blocked_on, blocked_reason, approve_plan, created_at, updated_at) VALUES ('Freeze task', 'doing', 'others', 'Freeze until Monday', 0, '2026-11-01T00:00:00Z', '2026-11-01T00:00:00Z')");
  createTaskTables(db);
  expect(reportTask(db, 1, { blocked: { on: "hold", reason: "Freeze until Monday" }, at: "2026-11-04T10:00:00Z" })).toMatchObject({ blockedOn: "hold", blockedReason: "Freeze until Monday" });
});

test("a board from before projects were removed drops the projects table and project_id column, keeping its tasks", () => {
  const db = new Database(":memory:");
  db.run("CREATE TABLE projects (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, parent_id INTEGER, created_at TEXT NOT NULL)");
  db.run("INSERT INTO projects (name, created_at) VALUES ('Relay', '2026-11-01T00:00:00Z')");
  db.run(`CREATE TABLE tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, details TEXT, project_id INTEGER, stage TEXT NOT NULL, status TEXT, status_at TEXT,
    blocked_on TEXT, blocked_reason TEXT, blocked_at TEXT, approve_plan INTEGER NOT NULL, plan TEXT, plan_at TEXT, plan_approved_at TEXT, cwd TEXT,
    created_at TEXT NOT NULL, updated_at TEXT NOT NULL, done_at TEXT
  )`);
  db.run("INSERT INTO tasks (title, project_id, stage, approve_plan, created_at, updated_at) VALUES ('Old task', 1, 'doing', 1, '2026-11-01T00:00:00Z', '2026-11-01T00:00:00Z')");
  createTaskTables(db);
  expect(db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'projects'").get()).toBeNull();
  const columns = db.query<{ name: string }, []>("SELECT name FROM pragma_table_info('tasks')").all().map((column) => column.name);
  expect(columns).not.toContain("project_id");
  expect(getTask(db, 1)).toMatchObject({ title: "Old task", stage: "doing" });
});

test("dependencies reject loops through other tasks without disturbing the existing links", () => {
  const db = openBoardStore(":memory:");
  const [a, b, c] = ["Publish", "Review", "Draft"].map((title) => createTask(db, { ...base, title }).id);
  changeDependency(db, a, b, "add");
  changeDependency(db, b, c, "add");
  changeDependency(db, a, b, "add");
  expect(() => changeDependency(db, c, a, "add")).toThrow(/already depends/);
  expect(() => changeDependency(db, c, c, "add")).toThrow(/itself/);
  expect(() => changeDependency(db, a, 999, "add")).toThrow(/no task/);
  expect(taskRelations(db, listTasks(db)).get(b)).toEqual({
    dependsOn: [{ id: c, ref: `T-${c}`, title: "Draft", shipped: false }],
    neededBy: [{ id: a, ref: `T-${a}`, title: "Publish", shipped: false }],
  });
  changeDependency(db, a, b, "remove");
  changeDependency(db, c, a, "add"); // The path from A to C no longer exists.
  deleteTask(db, c); // Forget both the link from B and the one to A.
  expect(db.query("SELECT * FROM task_dependencies").all()).toEqual([]);
  db.close();
});

test("dependencies are satisfied by shipping, not delivery, and follow a reopened task", () => {
  const db = openBoardStore(":memory:");
  const a = createTask(db, base).id;
  const b = createTask(db, base).id;
  changeDependency(db, a, b, "add");
  const shipped = () => taskRelations(db, listTasks(db)).get(a)!.dependsOn[0].shipped;
  finishTask(db, b, { note: "Ready", at: base.at });
  expect(shipped()).toBe(false);
  reportTask(db, b, { blocked: null, stage: "done", at: base.at });
  expect(shipped()).toBe(true);
  reportTask(db, b, { blocked: null, stage: "doing", at: base.at });
  expect(shipped()).toBe(false);
  db.close();
});

test("updateTask edits context, model, thinking level, approvePlan, and locks title only when renamed", () => {
  const db = openBoardStore(":memory:");
  const created = createTask(db, {
    ...base,
    stage: "idea",
    details: "Initial note",
    model: "anthropic/claude-opus-4-6",
    thinkingLevel: "high",
    approvePlan: true,
  });

  // Editing context and model without changing title leaves titleLocked false.
  const edited = updateTask(db, created.id, {
    details: "Initial note\n\nExtra context before start",
    model: null,
    thinkingLevel: "medium",
    approvePlan: false,
    at: "2026-11-04T10:30:00Z",
  });
  expect(edited).toMatchObject({
    title: base.title,
    titleLocked: false,
    details: "Initial note\n\nExtra context before start",
    model: null,
    thinkingLevel: "medium",
    approvePlan: false,
    updatedAt: "2026-11-04T10:30:00Z",
  });
  expect(taskEvents(db).get(created.id)?.[0]).toMatchObject({
    kind: "updated",
    text: "Updated context, model, plan approval",
  });

  // Explicit title change locks the title and records a retitled event.
  const renamed = updateTask(db, created.id, {
    title: "Roll out cache to EU",
    at: "2026-11-04T10:40:00Z",
  });
  expect(renamed).toMatchObject({
    title: "Roll out cache to EU",
    titleLocked: true,
    details: "Initial note\n\nExtra context before start",
    thinkingLevel: "medium",
  });
  expect(taskEvents(db).get(created.id)?.[0]).toMatchObject({
    kind: "retitled",
    text: "Roll out cache to EU",
  });

  // No-op patch leaves updatedAt and events untouched.
  const eventCount = taskEvents(db).get(created.id)?.length;
  const noop = updateTask(db, created.id, {
    title: "Roll out cache to EU",
    thinkingLevel: "medium",
    at: "2026-11-04T10:50:00Z",
  });
  expect(noop.updatedAt).toBe("2026-11-04T10:40:00Z");
  expect(taskEvents(db).get(created.id)?.length).toBe(eventCount);
  db.close();
});
