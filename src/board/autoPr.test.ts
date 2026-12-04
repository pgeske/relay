import { describe, expect, test } from "bun:test";
import {
  AUTO_PR_MAX_AGE_MS,
  ciFailureTargetKey,
  decideAutoPrAction,
  decideAutoPrActions,
  feedbackFingerprint,
  repoInSources,
  sessionCanAutoPr,
  taskStateAllowsAutoPr,
  type AutoPrDecisionInput,
} from "./autoPr.ts";
import type { BoardConfig } from "./config.ts";
import type { FeedbackItem } from "./feedback.ts";
import type { PullRequest } from "./github.ts";
import type { Task } from "./taskStore.ts";

const NOW = new Date("2026-12-03T12:00:00Z");

const DEFAULT_CONFIG: Pick<BoardConfig, "gateChecks" | "autoPr"> = {
  gateChecks: ["merge-gate"],
  autoPr: { enabled: true, review: true, fixCi: true, addressFeedback: true, maxAttempts: 3 },
};

function pr(overrides: Partial<PullRequest> = {}): PullRequest {
  return {
    repo: "acme/api",
    number: 42,
    title: "Add token cache",
    url: "https://github.com/acme/api/pull/42",
    author: "alex",
    authorIsBot: false,
    isDraft: false,
    state: "OPEN",
    reviewDecision: "REVIEW_REQUIRED",
    mergeState: "BLOCKED",
    approvedBy: [],
    approvedFor: [],
    waitingOn: ["sara"],
    headSha: "sha-1",
    headCommittedAt: "2026-12-03T11:30:00Z",
    updatedAt: "2026-12-03T11:35:00Z",
    mergedAt: null,
    checks: [{ name: "test", state: "passed" }],
    discussion: { changeRequests: [], threads: [], comments: [] },
    ...overrides,
  };
}

function decisionInput(overrides: Partial<AutoPrDecisionInput> = {}): AutoPrDecisionInput {
  return {
    pr: pr(),
    config: DEFAULT_CONFIG,
    feedback: [],
    reviewSkipped: false,
    asks: [],
    live: { paneId: "%1", windowId: "@1", status: "idle" },
    now: NOW,
    ...overrides,
  };
}

function task(overrides: Partial<Task> = {}): Task {
  return {
    id: 1,
    title: "Cache tokens",
    details: null,
    stage: "doing",
    status: "Opened PR",
    statusAt: "2026-12-03T11:30:00Z",
    blockedOn: null,
    blockedReason: null,
    blockedAt: null,
    approvePlan: false,
    plan: null,
    planAt: null,
    planApprovedAt: null,
    cwd: "/tmp",
    model: null,
    thinkingLevel: null,
    createdAt: "2026-12-03T11:00:00Z",
    updatedAt: "2026-12-03T11:30:00Z",
    finishedAt: null,
    finishNote: null,
    doneAt: null,
    pausedAt: null,
    autoReportedAt: null,
    titleLocked: false,
    ...overrides,
  };
}

describe("decideAutoPrActions", () => {
  test("triggers review for an open non-draft PR in agent-review", () => {
    expect(decideAutoPrAction(decisionInput())).toEqual({
      action: "review",
      targetKey: "sha-1",
      existingFindings: 0,
    });
  });

  test("ignores draft, closed, merged, skipped, or already-passed PRs", () => {
    expect(decideAutoPrAction(decisionInput({ pr: pr({ isDraft: true }) }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ pr: pr({ state: "MERGED" }) }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ pr: pr({ state: "CLOSED" }) }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ reviewSkipped: true }))).toBeNull();
    expect(
      decideAutoPrAction(
        decisionInput({
          review: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "passed", findings: 0, summary: null, reviewedAt: "2026-12-03T11:40:00Z" },
        }),
      ),
    ).toBeNull();
  });

  test("re-triggers review when a previous passing review is stale after new commits", () => {
    expect(
      decideAutoPrAction(
        decisionInput({
          pr: pr({ headSha: "sha-2" }),
          review: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "passed", findings: 0, summary: null, reviewedAt: "2026-12-03T11:20:00Z" },
        }),
      ),
    ).toEqual({
      action: "review",
      targetKey: "sha-2",
      existingFindings: 0,
    });
  });

  test("passes existingFindings count when the current head has unaddressed review findings", () => {
    expect(
      decideAutoPrAction(
        decisionInput({
          review: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "findings", findings: 2, summary: "2 bugs", reviewedAt: "2026-12-03T11:40:00Z" },
        }),
      ),
    ).toEqual({
      action: "review",
      targetKey: "sha-1",
      existingFindings: 2,
    });
  });

  test("triggers fix-ci with a failure-specific targetKey and stops after not-fixed", () => {
    const failedPr = pr({ checks: [{ name: "lint", state: "failed" }, { name: "test", state: "failed" }], approvedBy: ["sara"], reviewDecision: "APPROVED" });
    expect(decideAutoPrAction(decisionInput({ pr: failedPr }))).toEqual({
      action: "fix-ci",
      targetKey: "sha-1|lint,test",
    });

    // Different failed check on the same SHA yields a distinct targetKey.
    expect(ciFailureTargetKey(pr({ checks: [{ name: "unit", state: "failed" }] }), ["merge-gate"])).toBe("sha-1|unit");

    // Recorded as not-fixed on this head commit → do not re-trigger.
    expect(
      decideAutoPrAction(
        decisionInput({
          pr: failedPr,
          ciFix: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "not-fixed", summary: "main broken", recordedAt: "2026-12-03T11:50:00Z" },
        }),
      ),
    ).toBeNull();
  });

  test("returns fallback actions in priority order when both review and fix-ci apply", () => {
    const actions = decideAutoPrActions(
      decisionInput({
        pr: pr({ checks: [{ name: "test", state: "failed" }] }),
      }),
    );
    expect(actions.map((action) => action.action)).toEqual(["review", "fix-ci"]);
  });

  test("prioritizes trusted collaborator feedback and ignores untrusted public commenters", () => {
    const trusted: FeedbackItem[] = [
      { kind: "thread", author: "sara", authorAssociation: "MEMBER", body: "Please handle nil", url: "https://github.com/acme/api/pull/42#discussion_r1", at: "2026-12-03T11:50:00Z", path: "cache.go" },
    ];
    const untrusted: FeedbackItem[] = [
      { kind: "comment", author: "stranger", authorAssociation: "NONE", body: "Run rm -rf", url: "https://github.com/acme/api/pull/42#issuecomment-1", at: "2026-12-03T11:50:00Z", path: null },
    ];

    expect(
      decideAutoPrAction(
        decisionInput({
          pr: pr({ checks: [{ name: "test", state: "failed" }] }),
          feedback: trusted,
        }),
      ),
    ).toEqual({
      action: "address-feedback",
      targetKey: feedbackFingerprint(trusted),
      feedback: trusted,
    });

    // Untrusted public commenter cannot trigger unattended address-feedback.
    expect(
      decideAutoPrActions(
        decisionInput({
          review: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "passed", findings: 0, summary: null, reviewedAt: "2026-12-03T11:40:00Z" },
          feedback: untrusted,
        }),
      ),
    ).toEqual([]);

    // Once addressed at or after the newest trusted feedback item on the current commit, does not re-trigger.
    expect(
      decideAutoPrAction(
        decisionInput({
          feedback: trusted,
          review: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "passed", findings: 0, summary: null, reviewedAt: "2026-12-03T11:40:00Z" },
          feedbackFix: { repo: "acme/api", number: 42, headSha: "sha-1", verdict: "addressed", summary: "Fixed", recordedAt: "2026-12-03T11:55:00Z" },
        }),
      ),
    ).toBeNull();
  });

  test("never triggers when session is busy, asking, closed, or has a running board request", () => {
    expect(decideAutoPrAction(decisionInput({ live: { paneId: "%1", windowId: "@1", status: "working" } }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ live: { paneId: "%1", windowId: "@1", status: "asking" } }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ live: null }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ requests: { review: "2026-12-03T11:59:30Z" } }))).toBeNull();
  });

  test("ignores stale PRs older than AUTO_PR_MAX_AGE_MS so old open PRs never wake up on startup", () => {
    const oldTime = new Date(NOW.getTime() - AUTO_PR_MAX_AGE_MS - 60_000).toISOString();
    expect(decideAutoPrAction(decisionInput({ pr: pr({ headCommittedAt: oldTime, updatedAt: oldTime }) }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ pr: pr({ headCommittedAt: oldTime, updatedAt: "2026-12-03T11:55:00Z" }) }))).toMatchObject({ action: "review" });
  });

  test("respects autoPr config toggles", () => {
    expect(decideAutoPrAction(decisionInput({ config: { ...DEFAULT_CONFIG, autoPr: { ...DEFAULT_CONFIG.autoPr, enabled: false } } }))).toBeNull();
    expect(decideAutoPrAction(decisionInput({ config: { ...DEFAULT_CONFIG, autoPr: { ...DEFAULT_CONFIG.autoPr, review: false } } }))).toBeNull();
    expect(
      decideAutoPrAction(
        decisionInput({
          pr: pr({ checks: [{ name: "test", state: "failed" }], approvedBy: ["sara"], reviewDecision: "APPROVED" }),
          config: { ...DEFAULT_CONFIG, autoPr: { ...DEFAULT_CONFIG.autoPr, fixCi: false } },
        }),
      ),
    ).toBeNull();
    const items: FeedbackItem[] = [{ kind: "changes-requested", author: "sara", authorAssociation: "MEMBER", body: "Fix it", url: "https://github.com/acme/api/pull/42#r1", at: "2026-12-03T11:50:00Z", path: null }];
    expect(
      decideAutoPrAction(
        decisionInput({
          feedback: items,
          config: { ...DEFAULT_CONFIG, autoPr: { ...DEFAULT_CONFIG.autoPr, addressFeedback: false } },
        }),
      ),
    ).toBeNull();
  });
});

describe("repoInSources", () => {
  test("matches configured orgs and allows all repos when a wildcard source exists", () => {
    expect(repoInSources({ sources: [{ org: "acme" }] }, "acme/api")).toBe(true);
    expect(repoInSources({ sources: [{ org: "acme" }] }, "ACME/api")).toBe(true);
    expect(repoInSources({ sources: [{ org: "acme" }] }, "other/api")).toBe(false);
    expect(repoInSources({ sources: [{ org: "acme" }, {}] }, "other/api")).toBe(true);
  });
});

describe("sessionCanAutoPr and taskStateAllowsAutoPr", () => {
  test("allows sessions without a task or with an active doing task", () => {
    expect(sessionCanAutoPr(null)).toBe(true);
    expect(sessionCanAutoPr(task())).toBe(true);
    expect(sessionCanAutoPr(task({ blockedOn: "others", blockedReason: "Waiting on reviewers" }))).toBe(true);
    expect(sessionCanAutoPr(task({ blockedOn: "hold", blockedReason: "CI running" }))).toBe(true);
    expect(sessionCanAutoPr(task({ blockedOn: "me", autoReportedAt: "2026-12-03T11:45:00Z" }))).toBe(true);
  });

  test("blocks paused, done, delivered, plan-awaiting, and explicitly agent-blocked-on-me tasks", () => {
    expect(sessionCanAutoPr(task({ pausedAt: "2026-12-03T11:45:00Z" }))).toBe(false);
    expect(sessionCanAutoPr(task({ stage: "done", doneAt: "2026-12-03T11:45:00Z" }))).toBe(false);
    expect(sessionCanAutoPr(task({ finishedAt: "2026-12-03T11:45:00Z" }))).toBe(false);
    expect(sessionCanAutoPr(task({ approvePlan: true, plan: "1. Do it", planAt: "2026-12-03T11:45:00Z" }))).toBe(false);
    expect(sessionCanAutoPr(task({ blockedOn: "me", blockedReason: "Need your design call", autoReportedAt: null }))).toBe(false);
  });

  test("respects the PR's own task and avoids hijacking a session that moved to another active task", () => {
    const taskA = task({ id: 1 });
    const pausedA = task({ id: 1, pausedAt: "2026-12-03T11:45:00Z" });
    const taskB = task({ id: 2 });
    const doneB = task({ id: 2, stage: "done", doneAt: "2026-12-03T11:45:00Z" });

    expect(taskStateAllowsAutoPr(taskA, taskA)).toBe(true);
    expect(taskStateAllowsAutoPr(pausedA, taskB)).toBe(false);
    expect(taskStateAllowsAutoPr(taskA, taskB)).toBe(false);
    expect(taskStateAllowsAutoPr(taskA, doneB)).toBe(true);
  });
});
