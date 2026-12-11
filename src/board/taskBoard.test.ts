import { describe, expect, test } from "bun:test";
import { placeTask, taskBoardView, type TaskInputs, type TaskSessionInfo, type TaskSessionLink } from "./taskBoard.ts";
import { actionBriefKey, type Task } from "./taskStore.ts";

const now = new Date("2026-11-04T12:00:00Z");
const minutesAgo = (minutes: number) => new Date(now.getTime() - minutes * 60_000).toISOString();

function task(overrides: Partial<Task> = {}): Task {
  return {
    id: 1,
    title: "Roll out the cache",
    details: null,
    stage: "doing",
    status: null,
    statusAt: null,
    blockedOn: null,
    blockedReason: null,
    blockedAt: null,
    approvePlan: true,
    plan: null,
    planAt: null,
    planApprovedAt: null,
    cwd: null,
    model: null,
    thinkingLevel: null,
    createdAt: minutesAgo(120),
    updatedAt: minutesAgo(60),
    finishedAt: null,
    finishNote: null,
    doneAt: null,
    pausedAt: null,
    autoReportedAt: null,
    titleLocked: false,
    ...overrides,
  };
}

function session(status: "working" | "idle" | "asking" | null, activeMinutesAgo = 5, onTask = true): TaskSessionLink {
  return {
    sessionFile: "/sessions/a.jsonl",
    title: "Cache rollout",
    cwd: null,
    live: status ? { paneId: "%1", windowId: "@1", status } : null,
    activeAt: minutesAgo(activeMinutesAgo),
    onTask,
  };
}

/** The board for these tasks, each `sessions` entry linking a session to a task. */
function boardOf(tasks: Task[], sessions: { taskId: number; info: TaskSessionInfo }[] = []) {
  const links = sessions.map(({ taskId, info }) => ({ taskId, sessionFile: info.sessionFile, linkedAt: minutesAgo(60) }));
  const sessionInfo = new Map(sessions.map(({ info }) => [info.sessionFile, info]));
  return taskBoardView({ tasks, relations: new Map(), events: new Map(), sessions: links, sessionInfo, prs: new Map(), board: null, dismissed: new Set(), workstreams: new Map(), summaries: new Map(), briefs: new Map(), now }, "/home");
}

describe("whose move a task waits on", () => {
  test("intent can be approved during review; a clean verdict still waits and blockers don't ask", () => {
    const link = "https://github.com/acme/widgets/pull/3";
    const target = { pr: link, head: "a".repeat(40) };
    const pending = task({ review: { link, target }, plan: "Reduces latency", planAt: minutesAgo(2) });
    const card = boardOf([pending], [{ taskId: 1, info: session("working") }]).columns.flatMap((c) => c.cards)[0];
    expect(card.turn.id).toBe("you");
    expect(card.steps[0]).toMatchObject({ label: "Approve Intent", planRevision: pending.planAt });
    expect(placeTask({ ...pending, planApprovedAt: minutesAgo(1) }, [session("working")], [], now).turn).toBe("agent");
    const clean = { ...pending, review: { link, target: { ...target, verdict: "passed" as const } } };
    expect(placeTask(clean, [session("idle")], [], now).reason).toContain("Review passed");
    const feedback = task({ ...pending, approvePlan: false, finishedAt: minutesAgo(1), review: { link, target: { ...target, verdict: "blockers" } } });
    expect(boardOf([feedback]).columns.flatMap((c) => c.cards)[0].steps[0].action).toBe("ship");
  });

  test("a working agent needs nothing from you, even with a block it hasn't cleared yet", () => {
    expect(placeTask(task({ blockedOn: "me", blockedAt: minutesAgo(30) }), [session("working")], [], now).turn).toBe("agent");
  });

  test("an agent asking a question in the terminal needs you, not Agent working", () => {
    expect(placeTask(task(), [session("asking")], [], now)).toMatchObject({ turn: "you", reason: "Answer the agent's question" });
    // Even a delivered task or a task with a working sibling still needs your answer first.
    expect(placeTask(task({ blockedOn: "others" }), [session("asking")], [], now)).toMatchObject({ turn: "you", reason: "Answer the agent's question" });
  });

  test("a plan waiting for approval needs you, and says for how long", () => {
    const placed = placeTask(task({ stage: "plan", plan: "1. Turn it on", planAt: minutesAgo(12) }), [session("idle")], [], now);
    expect(placed).toMatchObject({ turn: "you", reason: "Approve the plan", since: "12m" });
  });

  test("a plan on a task that skips approval doesn't wait for you", () => {
    const placed = placeTask(task({ approvePlan: false, plan: "1. Turn it on", planAt: minutesAgo(12), blockedOn: "others", blockedAt: minutesAgo(10) }), [session("idle")], [], now);
    expect(placed.turn).toBe("others");
  });

  test("a PR ready to merge needs you even while the agent says it waits on others", () => {
    const placed = placeTask(task({ blockedOn: "others", blockedAt: minutesAgo(10) }), [session("idle")], [{ ref: "acme/api#1", lane: "ready" }], now);
    expect(placed).toMatchObject({ turn: "you", reason: "Merge api#1" });
  });

  test("a PR in human review is waiting on others, not on you", () => {
    expect(placeTask(task(), [session("idle")], [{ ref: "acme/api#1", lane: "human-review" }], now).turn).toBe("others");
  });

  test("a PR waiting for your click beats another waiting on reviewers", () => {
    const prs = [
      { ref: "acme/api#1", lane: "human-review" as const },
      { ref: "acme/api#2", lane: "agent-review" as const },
    ];
    expect(placeTask(task(), [session("idle")], prs, now)).toMatchObject({ turn: "you", reason: "Run agent review on api#2" });
  });

  test("an approved PR that can't merge yet distinguishes your fix, missing approvals, and unmovable holds", () => {
    const approved = (ci: "failed" | "running" | "passed", mergeBlocker: string | null = null, waitingSince: string | null = null) => [
      { ref: "acme/api#1", lane: "approved-blocked" as const, ci, mergeBlocker, waitingSince },
    ];
    expect(placeTask(task(), [session("idle")], approved("running"), now)).toMatchObject({ turn: "hold", reason: "api#1: CI running" });
    expect(placeTask(task(), [session("idle")], approved("failed"), now)).toMatchObject({ turn: "you", reason: "Fix CI on api#1" });
    expect(placeTask(task(), [session("idle")], approved("passed", "Merge conflicts"), now)).toMatchObject({ turn: "you", reason: "Resolve conflicts on api#1" });
    expect(placeTask(task(), [session("idle")], approved("passed", "Behind its base branch"), now)).toMatchObject({ turn: "you", reason: "Update api#1 from base branch" });
    expect(placeTask(task(), [session("idle")], approved("passed", "Blocked by branch rules"), now)).toMatchObject({ turn: "hold", reason: "api#1: blocked by branch rules" });
    expect(placeTask(task(), [session("idle")], approved("passed", "1 approval missing", minutesAgo(120)), now)).toMatchObject({ turn: "others", reason: "api#1: 1 approval missing" });
    expect(placeTask(task(), [session("idle")], approved("passed", "1 approval missing", minutesAgo(26 * 60)), now)).toMatchObject({ turn: "bump", reason: "api#1: 1 approval missing", since: "1d" });
  });

  test("a PR with changes requested tells you to address its feedback", () => {
    expect(placeTask(task(), [session("idle")], [{ ref: "acme/api#1", lane: "changes-requested" }], now)).toMatchObject({
      turn: "you",
      reason: "Address feedback on api#1",
    });
  });

  test("unmovable waits (hold or legacy progress) stay On hold even after 24h", () => {
    const upgrading = task({ blockedOn: "progress", blockedReason: "Cluster upgrade in staging underway", blockedAt: minutesAgo(15) });
    expect(placeTask(upgrading, [session("idle")], [], now)).toMatchObject({ turn: "hold", reason: "Cluster upgrade in staging underway", since: "15m" });
    const frozen = task({ blockedOn: "hold", blockedReason: "Code freeze until Monday", blockedAt: minutesAgo(48 * 60) });
    expect(placeTask(frozen, [session("idle")], [], now)).toMatchObject({ turn: "hold", reason: "Code freeze until Monday", since: "2d" });
    // A PR you can merge still comes first.
    expect(placeTask(upgrading, [session("idle")], [{ ref: "acme/api#1", lane: "ready" }], now).turn).toBe("you");
  });

  test("waiting on people turns into Time to bump at 24h unless classified as hold or recently bumped on its PR", () => {
    const fresh = task({ blockedOn: "others", blockedReason: "Waiting on Sam", blockedAt: minutesAgo(23 * 60) });
    expect(placeTask(fresh, [session("idle")], [], now)).toMatchObject({ turn: "others", since: "23h" });

    const stale = task({ blockedOn: "others", blockedReason: "Waiting on Sam", blockedAt: minutesAgo(24 * 60) });
    expect(placeTask(stale, [session("idle")], [], now)).toMatchObject({ turn: "bump", since: "1d" });

    // Classified as hold via waitKinds (e.g. existing DB row for a freeze): never nags to bump.
    const legacyFreeze = task({ blockedOn: "others", blockedReason: "Freeze until Monday", blockedAt: minutesAgo(48 * 60) });
    expect(placeTask(legacyFreeze, [session("idle")], [], now, new Map([["Freeze until Monday", "hold"]]))).toMatchObject({ turn: "hold", since: "2d" });

    // Bumping all open human-review PRs on the PR board resets the task's wait clock.
    const prBumped = placeTask(stale, [session("idle")], [{ ref: "acme/api#1", lane: "human-review", waitingSince: minutesAgo(30), lastBumpedAt: minutesAgo(30) }], now);
    expect(prBumped).toMatchObject({ turn: "others", since: "30m" });

    // A PR in human review without explicit blockedOn also flips to bump after 24h.
    expect(placeTask(task(), [session("idle")], [{ ref: "acme/api#1", lane: "human-review", waitingSince: minutesAgo(25 * 60) }], now)).toMatchObject({
      turn: "bump",
      reason: "api#1 is waiting on reviewers",
      since: "1d",
    });
  });

  test("a task in Time to bump offers Bump (with a session) and Mark Bumped in its menu", () => {
    const stale = task({ blockedOn: "others", blockedReason: "Waiting on Sam", blockedAt: minutesAgo(30 * 60) });
    const withSession = boardOf([stale], [{ taskId: 1, info: session("idle") }]).columns.flatMap((c) => c.cards)[0];
    expect(withSession.turn).toMatchObject({ id: "bump", label: "Time to bump", since: "1d" });
    expect(withSession.steps.map((s) => s.action)).toEqual(["bump"]);
    expect(withSession.menu.map((m) => m.action)).toContain("mark-bumped");

    const noSession = boardOf([stale]).columns.flatMap((c) => c.cards)[0];
    expect(noSession.steps).toEqual([]);
    expect(noSession.menu.map((m) => m.action)).toContain("mark-bumped");
  });

  test("a session that moved on to another task doesn't count as working on this one", () => {
    expect(placeTask(task(), [session("working", 1, false)], [], now)).toMatchObject({ turn: "idle", reason: "Its session moved on to another task" });
  });

  test("a task you blocked stays blocked, even with its agent working or a PR ready, says its stage, and offers Resume", () => {
    const blocked = task({ pausedAt: minutesAgo(20), blockedOn: "me", blockedAt: minutesAgo(30) });
    expect(placeTask(blocked, [session("working")], [{ ref: "acme/api#1", lane: "ready" }], now)).toMatchObject({ turn: "blocked", reason: "Was in Doing", since: "20m" });

    const card = boardOf([blocked]).columns.flatMap((column) => column.cards)[0];
    expect(card.turn).toMatchObject({ id: "blocked", label: "Blocked" });
    expect(card.steps.map((step) => step.action)).toEqual(["resume"]);
    expect(card.menu.map((item) => item.action)).toContain("unblock");
    expect(card.menu.map((item) => item.action)).not.toContain("block");
  });

  test("any task in play can be blocked, but not one shipped, delivered, or not started", () => {
    const menuOf = (t: Task) => boardOf([t]).columns.flatMap((column) => column.cards)[0].menu.map((item) => item.action);
    expect(menuOf(task({ blockedOn: "others", blockedAt: minutesAgo(5) }))).toContain("block");
    expect(menuOf(task({ stage: "done", doneAt: minutesAgo(5) }))).not.toContain("block");
    expect(menuOf(task({ finishedAt: minutesAgo(5) }))).not.toContain("block");
    expect(menuOf(task({ stage: "idea" }))).not.toContain("block");
  });

  test("Refresh Status is offered on a task in play with a session on it, not one delivered, set aside, awaiting plan approval, or without a session", () => {
    const menuWith = (t: Task, sessions: TaskSessionLink[]) =>
      boardOf([t], sessions.map((info) => ({ taskId: t.id, info }))).columns.flatMap((column) => column.cards)[0].menu.map((item) => item.action);
    expect(menuWith(task({ blockedOn: "me", blockedAt: minutesAgo(5) }), [session("idle")])).toContain("refresh");
    expect(menuWith(task(), [session("working")])).toContain("refresh");
    expect(menuWith(task(), [])).not.toContain("refresh");
    expect(menuWith(task({ finishedAt: minutesAgo(5) }), [session("idle")])).not.toContain("refresh");
    expect(menuWith(task({ pausedAt: minutesAgo(5) }), [session("idle")])).not.toContain("refresh");
    expect(menuWith(task({ stage: "plan", plan: "1. Turn it on", planAt: minutesAgo(5) }), [session("idle")])).not.toContain("refresh");
  });

  test("an agent that stopped without saying anything is your turn", () => {
    const placed = placeTask(task(), [session("idle", 7)], [{ ref: "acme/api#1", lane: "merged" }], now);
    expect(placed).toMatchObject({ turn: "you", reason: "Check why the agent stopped", since: "7m" });
  });

  test("a task with only closed sessions is idle; one never started is an idea", () => {
    expect(placeTask(task(), [session(null)], [], now).turn).toBe("idle");
    expect(placeTask(task({ stage: "idea" }), [], [], now).turn).toBe("idea");
    // Started and moved on, but its session is gone: idle, not an idea.
    expect(placeTask(task({ stage: "research" }), [], [], now).turn).toBe("idle");
  });

  test.each(["idle", null] as const)("a linked session (%s) opens from its row, without a second footer action", (status) => {
    const card = boardOf([task()], [{ taskId: 1, info: session(status) }]).columns.flatMap((column) => column.cards)[0];
    expect(card.session?.open.action).toBe("open");
    expect(card.steps).toEqual([]);
  });

  test("a task whose only session made it and moved on offers Start, not that other task's session", () => {
    const info: TaskSessionInfo = { sessionFile: "/sessions/a.jsonl", title: "Other work", cwd: null, live: { paneId: "%1", windowId: "@1", status: "working" }, activeAt: minutesAgo(1) };
    // The session registered task 2, then went back to task 1.
    const links = [
      { taskId: 2, sessionFile: info.sessionFile, linkedAt: minutesAgo(10) },
      { taskId: 1, sessionFile: info.sessionFile, linkedAt: minutesAgo(5) },
    ];
    const stepsOf = (handedOff: Task) => {
      const view = taskBoardView({ tasks: [task(), handedOff], relations: new Map(), events: new Map(), sessions: links, sessionInfo: new Map([[info.sessionFile, info]]), sessionModel: () => "acme/current", prs: new Map(), board: null, dismissed: new Set(), workstreams: new Map(), summaries: new Map(), briefs: new Map(), now }, "/home");
      const cards = view.columns.flatMap((column) => column.cards);
      const card = cards.find((c) => c.id === 2)!;
      expect(cards.find((c) => c.id === 1)?.session?.model).toBe("acme/current");
      expect(card.session?.model).toBeNull();
      return { turn: card.turn.id, steps: card.steps.map((step) => step.action) };
    };
    expect(stepsOf(task({ id: 2, stage: "idea" }))).toEqual({ turn: "idea", steps: ["start"] });
    expect(stepsOf(task({ id: 2, stage: "research" }))).toEqual({ turn: "idle", steps: ["start"] });
  });

  test("a task its agent delivered waits for you to ship it, ahead of everything but a working agent", () => {
    const finished = task({ finishedAt: minutesAgo(3), finishNote: "Shipped it", blockedOn: "me", blockedAt: minutesAgo(30) });
    expect(placeTask(finished, [session("idle")], [{ ref: "acme/api#1", lane: "ready" }], now)).toMatchObject({ turn: "you", delivered: true, since: "3m" });
    // Still writing its last reply: it's working until it stops.
    expect(placeTask(finished, [session("working")], [], now)).toMatchObject({ turn: "agent", delivered: false });
  });

  test("a delivered task counts as needing you, and offers shipping it or sending it back instead of Mark Shipped", () => {
    const view = boardOf([task({ stage: "doing", finishedAt: minutesAgo(3), finishNote: "Shipped it" })]);
    const card = view.columns.find((column) => column.id === "ship")!.cards[0];
    expect(view.needsYou).toBe(1);
    expect(card.steps.map((step) => step.action)).toEqual(["ship", "send-back"]);
    expect(card.menu.map((item) => item.action)).not.toContain("done");
    expect(card.finish).toMatchObject({ text: "Shipped it", awaiting: true });
  });
});

describe("the columns", () => {
  test("run in the order work moves, ending with Ready to ship, Blocked, and Shipped", () => {
    expect(boardOf([]).columns.map((column) => column.id)).toEqual(["idea", "research", "plan", "doing", "ship", "blocked", "done"]);
  });

  test("hold each task in its stage's column while it moves, and in Blocked once it stopped until someone acts or you blocked it", () => {
    const tasks = [
      task({ id: 1, stage: "idea" }),
      task({ id: 2, stage: "research", pausedAt: minutesAgo(5) }),
      task({ id: 3, stage: "doing", blockedOn: "others", blockedAt: minutesAgo(5) }),
      task({ id: 4, stage: "plan", blockedOn: "me", blockedAt: minutesAgo(5) }),
      task({ id: 5, stage: "done", doneAt: minutesAgo(5) }),
      // Its agent is still at it, so it hasn't stopped to wait yet.
      task({ id: 6, stage: "doing", blockedOn: "others", blockedAt: minutesAgo(5) }),
      task({ id: 7, stage: "doing", blockedOn: "progress", blockedAt: minutesAgo(5) }),
    ];
    const view = boardOf(tasks, [{ taskId: 6, info: { ...session("working"), sessionFile: "/sessions/6.jsonl" } }]);
    const where = new Map(view.columns.flatMap((column) => column.cards.map((card) => [card.id, column.id])));
    expect(Object.fromEntries(where)).toEqual({ 1: "idea", 2: "blocked", 3: "blocked", 4: "blocked", 5: "done", 6: "doing", 7: "blocked" });
  });

  test("put your move on top, then what's moving, then bumpable, then others', then holds, then what's parked", () => {
    const tasks = [
      task({ id: 1 }),
      task({ id: 2, blockedOn: "others", blockedAt: minutesAgo(5) }),
      task({ id: 3, blockedOn: "me", blockedAt: minutesAgo(5) }),
      task({ id: 4 }),
      task({ id: 5, pausedAt: minutesAgo(5) }),
      task({ id: 6, blockedOn: "progress", blockedAt: minutesAgo(5) }),
      task({ id: 7, blockedOn: "others", blockedAt: minutesAgo(30 * 60) }),
      task({ id: 8, blockedOn: "hold", blockedAt: minutesAgo(48 * 60) }),
    ];
    const view = boardOf(tasks, [{ taskId: 4, info: { ...session("working"), sessionFile: "/sessions/4.jsonl" } }]);
    const cardsOf = (id: string) => view.columns.find((column) => column.id === id)!.cards.map((card) => [card.id, card.turn.id]);
    expect(cardsOf("doing")).toEqual([
      [4, "agent"],
      [1, "idle"],
    ]);
    expect(cardsOf("blocked")).toEqual([
      [3, "you"],
      [7, "bump"],
      [2, "others"],
      [8, "hold"],
      [6, "hold"],
      [5, "blocked"],
    ]);
  });
});

describe("an untracked session", () => {
  function untracked(status: "working" | "idle" | "asking") {
    const info: TaskSessionInfo = { ...session(status), sessionFile: "/sessions/loose.jsonl", title: "Quick question" };
    const view = taskBoardView(
      { tasks: [], relations: new Map(), events: new Map(), sessions: [], sessionInfo: new Map([[info.sessionFile, info]]), prs: new Map(), board: null, dismissed: new Set(), workstreams: new Map(), summaries: new Map(), briefs: new Map(), now },
      "/home",
    );
    return view.untracked[0];
  }

  test("closes right away while idle, but asks first while working or asking you", () => {
    expect(untracked("idle").close).toMatchObject({ action: "close-session", label: "Close Session", confirm: null });
    expect(untracked("working").close.confirm).toMatchObject({ title: 'Close "Quick question"?', button: "Close Session", destructive: true });
    expect(untracked("asking").close.confirm).toMatchObject({ title: 'Close "Quick question"?', button: "Close Session", destructive: true });
  });
});

describe("the overview", () => {
  function boardWith(tasks: Task[], extra: Partial<TaskInputs> = {}) {
    return taskBoardView(
      { tasks, relations: new Map(), events: new Map(), sessions: [], sessionInfo: new Map(), prs: new Map(), board: null, dismissed: new Set(), workstreams: new Map(), summaries: new Map(), briefs: new Map(), now, ...extra },
      "/home",
    );
  }

  test("ranks what needs you by what it frees up: what other tasks wait on, then what takes a click, then what's waited longest", () => {
    const oldest = task({ id: 1, blockedOn: "me", blockedReason: "Which region first?", blockedAt: minutesAgo(60) });
    const plan = task({ id: 2, plan: "1. Do it", planAt: minutesAgo(10) });
    const unblocker = task({ id: 3, blockedOn: "me", blockedReason: "Send the draft", blockedAt: minutesAgo(5) });
    const waiting = task({ id: 4, blockedOn: "others", blockedReason: "Waiting on Sam", blockedAt: minutesAgo(30) });
    const stale = task({ id: 5, blockedOn: "others", blockedReason: "Waiting on storage team", blockedAt: minutesAgo(36 * 60) });
    const frozen = task({ id: 6, blockedOn: "hold", blockedReason: "Code freeze until Monday", blockedAt: minutesAgo(48 * 60) });
    const relations = new Map([[3, { dependsOn: [], neededBy: [{ id: 4, ref: "T-4", title: "Next step", shipped: false }] }]]);

    const overview = boardWith([oldest, plan, unblocker, waiting, stale, frozen], { relations, workstreams: new Map([[3, ["Search", "Indexing"]]]) }).overview;
    expect(overview.upNext).toEqual([
      { id: 3, why: "Unblocks T-4 · Waiting 5m", workstream: "Search › Indexing" },
      { id: 2, why: "Takes a minute · Waiting 10m", workstream: null },
      { id: 1, why: "Waiting 1h", workstream: null },
    ]);
    expect(overview.toBump).toEqual([5]);
    expect(overview.counts).toEqual({ moving: 0, bump: 1, waiting: 1, hold: 1, parked: 0 });
  });

  test("groups open tasks into the workstreams relay found and their parts, the one needing you first and tasks in none last, with each row's short line", () => {
    const long = "PR #41 has the retry fix and full manual test results; awaiting Sam's approval";
    const tasks = [
      task({ id: 1, blockedOn: "others", blockedReason: long }),
      task({ id: 2, blockedOn: "me", blockedReason: "Pick a plan tier" }),
      task({ id: 3, stage: "idea" }),
      task({ id: 4, stage: "done", doneAt: minutesAgo(90) }),
      task({ id: 5, status: "Tests running" }),
    ];
    const workstreams = new Map<number, string[] | null>([
      [1, ["Search", "Indexing"]],
      [2, ["Billing"]],
      [3, null],
      [4, ["Search"]],
      [5, ["Search"]],
    ]);
    const view = boardWith(tasks, {
      workstreams,
      summaries: new Map([["Search", { text: "Index fix waits on Sam", at: minutesAgo(5), basis: "x" }]]),
      briefs: new Map([[long, "Waiting on Sam's approval"]]),
    });
    expect(view.overview.workstreams).toEqual([
      { id: "Billing", name: "Billing", summary: null, taskIds: [2], parts: [], needsYou: 1, toBump: 0, shipped: 0 },
      { id: "Search", name: "Search", summary: "Index fix waits on Sam", taskIds: [5], parts: [{ id: "Search › Indexing", name: "Indexing", taskIds: [1] }], needsYou: 0, toBump: 0, shipped: 1 },
      { id: "", name: "Other", summary: null, taskIds: [3], parts: [], needsYou: 0, toBump: 0, shipped: 0 },
    ]);
    const brief = new Map(view.columns.flatMap((column) => column.cards).map((card) => [card.id, card.brief]));
    expect(brief.get(1)).toBe("Waiting on Sam's approval");
    expect(brief.get(2)).toBe("Pick a plan tier");
    expect(brief.get(3)).toBe("Not started");
  });

  test("prefers an action brief over a plain brief for tasks that need you", () => {
    const passive = "Design doc awaiting your review";
    const t = task({ id: 1, blockedOn: "me", blockedReason: passive });
    const view = boardWith([t], {
      briefs: new Map([
        [passive, "Design doc awaiting review"],
        [actionBriefKey(passive), "Review the design doc"],
      ]),
    });
    const card = view.columns.flatMap((column) => column.cards)[0];
    expect(card.brief).toBe("Review the design doc");
  });
});

  test("exposes launch model, thinking level, and approvePlan on idea cards", () => {
    const view = boardOf([
      task({ id: 1, stage: "idea", model: "openai/gpt-5", thinkingLevel: "high", approvePlan: false }),
      task({ id: 2, stage: "idea", model: null, thinkingLevel: null, approvePlan: true }),
    ]);
    const cards = new Map(view.columns.flatMap((column) => column.cards).map((card) => [card.id, card]));
    expect(cards.get(1)).toMatchObject({ model: "openai/gpt-5", thinkingLevel: "high", approvePlan: false });
    expect(cards.get(2)).toMatchObject({ model: null, thinkingLevel: null, approvePlan: true });
  });
