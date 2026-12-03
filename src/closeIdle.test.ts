import { expect, test } from "bun:test";
import { formatCloseSummary, planIdleCleanup } from "./closeIdle.ts";
import type { Pane } from "./tmux.ts";

function pane(overrides: Partial<Pane> = {}): Pane {
  return {
    sessionName: "relay",
    windowId: "@1",
    windowIndex: 1,
    windowActive: false,
    sessionAttached: true,
    paneId: "%1",
    panePid: "100",
    paneTty: "/dev/ttys001",
    command: "omp",
    cwd: "/Users/dev/project",
    bellFlag: false,
    title: "π > Idle task",
    ...overrides,
  };
}

test("closes idle omp tabs while keeping working, asking, and non-omp tabs open", () => {
  const plan = planIdleCleanup([
    pane({ windowId: "@1", paneId: "%1", title: "π ⠋ Working task" }),
    pane({ windowId: "@2", paneId: "%2", title: "π > Idle task", windowActive: true }),
    pane({ windowId: "@3", paneId: "%3", title: "π ! Asking task" }),
    pane({ windowId: "@4", paneId: "%4", title: "π: Status disabled idle" }),
    pane({ windowId: "@5", paneId: "%5", command: "zsh", title: "zsh" }),
  ]);

  expect(plan).toEqual({
    closeWindowIds: ["@2", "@4"],
    freshTabs: [],
  });
});

test("keeps a split window open if any pane is active or non-omp, and closes it when all panes are idle omp", () => {
  const plan = planIdleCleanup([
    // Split with one idle omp pane and one working omp pane: keep.
    pane({ windowId: "@1", paneId: "%1", title: "π > Idle pane" }),
    pane({ windowId: "@1", paneId: "%2", title: "π ⠙ Running pane" }),
    // Split with one idle omp pane and a shell pane: keep.
    pane({ windowId: "@2", paneId: "%3", title: "π > Idle pane" }),
    pane({ windowId: "@2", paneId: "%4", command: "zsh", title: "zsh" }),
    // Split where both panes are idle omp: close once.
    pane({ windowId: "@3", paneId: "%5", title: "π > Idle one" }),
    pane({ windowId: "@3", paneId: "%6", title: "π > Idle two" }),
  ]);

  expect(plan).toEqual({
    closeWindowIds: ["@3"],
    freshTabs: [],
  });
});

test("opens a fresh tab in the active tab's folder when every tab in a session is idle", () => {
  const plan = planIdleCleanup([
    pane({ windowId: "@1", paneId: "%1", cwd: "/Users/dev/one", title: "π > First done" }),
    pane({ windowId: "@2", paneId: "%2", cwd: "/Users/dev/two", title: "π > Second done", windowActive: true }),
  ]);

  expect(plan).toEqual({
    closeWindowIds: ["@1", "@2"],
    freshTabs: [{ sessionName: "relay", cwd: "/Users/dev/two" }],
  });
});

test("opens a fresh tab when the only tab is a named idle session, but leaves a single blank New session alone", () => {
  expect(
    planIdleCleanup([pane({ windowId: "@1", cwd: "/Users/dev/app", title: "π > Old finished work" })]),
  ).toEqual({
    closeWindowIds: ["@1"],
    freshTabs: [{ sessionName: "relay", cwd: "/Users/dev/app" }],
  });

  // Title matches basename(cwd), so parsePaneTitle treats it as an unnamed "New session".
  expect(
    planIdleCleanup([pane({ windowId: "@1", cwd: "/Users/dev/app", title: "π > app" })]),
  ).toEqual({
    closeWindowIds: [],
    freshTabs: [],
  });
});

test("plans each tmux session independently and handles empty pane lists", () => {
  expect(planIdleCleanup([])).toEqual({ closeWindowIds: [], freshTabs: [] });

  const plan = planIdleCleanup([
    pane({ sessionName: "relay", windowId: "@1", paneId: "%1", title: "π ⠇ Running" }),
    pane({ sessionName: "relay", windowId: "@2", paneId: "%2", title: "π > Done" }),
    pane({ sessionName: "other", windowId: "@3", paneId: "%3", cwd: "/tmp", title: "π > Done elsewhere" }),
  ]);

  expect(plan).toEqual({
    closeWindowIds: ["@2", "@3"],
    freshTabs: [{ sessionName: "other", cwd: "/tmp" }],
  });
});

test("formatCloseSummary formats singular, plural, and zero counts", () => {
  expect(formatCloseSummary(0)).toBe("No idle tabs to close");
  expect(formatCloseSummary(1)).toBe("Closed 1 idle tab");
  expect(formatCloseSummary(4)).toBe("Closed 4 idle tabs");
});
