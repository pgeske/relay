import { describe, expect, test } from "bun:test";
import { parseNewTask, parseTaskEdit, startPrompt } from "./taskServe.ts";
import type { Task } from "./taskStore.ts";

function sampleTask(overrides: Partial<Task> = {}): Task {
  return {
    id: 42,
    title: "Clean up feature flag",
    details: null,
    stage: "idea",
    status: null,
    statusAt: null,
    blockedOn: null,
    blockedReason: null,
    blockedAt: null,
    approvePlan: true,
    plan: null,
    planAt: null,
    planApprovedAt: null,
    cwd: "/tmp",
    model: null,
    thinkingLevel: null,
    createdAt: "2026-11-04T10:00:00Z",
    updatedAt: "2026-11-04T10:00:00Z",
    finishedAt: null,
    finishNote: null,
    doneAt: null,
    pausedAt: null,
    autoReportedAt: null,
    titleLocked: false,
    ...overrides,
  };
}

describe("parseNewTask", () => {
  test("a review needs a PR or Slack message, but no additional details", () => {
    const link = "https://acme.slack.com/archives/C123/p1234567890123456?thread_ts=123.45";
    expect(parseNewTask({ reviewLink: link, approvePlan: false })).toMatchObject({ reviewLink: link, approvePlan: true, details: "" });
    const pr = "https://github.com/acme/widgets/pull/123/files#diff-abc";
    expect(parseNewTask({ reviewLink: pr, details: "  Focus on latency  " })).toMatchObject({ reviewLink: pr, details: "Focus on latency" });
    for (const reviewLink of ["", "https://example.org/pull/12", "https://github.com/acme/widgets/issues/1", "https://acme.slack.com/archives/C123"]) {
      expect(() => parseNewTask({ reviewLink, details: "Review" })).toThrow("link");
    }
    expect(() => parseNewTask({ details: "" })).toThrow("details");
  });

  test("defaults approvePlan to false and honors explicit true or false", () => {
    expect(parseNewTask({ details: "Fix login timeout" }).approvePlan).toBe(false);
    expect(parseNewTask({ details: "Fix login timeout", approvePlan: true }).approvePlan).toBe(true);
    expect(parseNewTask({ details: "Fix login timeout", approvePlan: false }).approvePlan).toBe(false);
  });
});

describe("parseTaskEdit", () => {
  test("distinguishes omitted keys from explicit null resets", () => {
    const modelOnly = parseTaskEdit({ task: 12, model: null, thinkingLevel: "high" });
    expect(modelOnly).toEqual({
      task: 12,
      title: undefined,
      details: undefined,
      images: [],
      approvePlan: undefined,
      model: null,
      thinkingLevel: "high",
      start: false,
    });
  });

  test("parses full ticket edit and normalizes title whitespace", () => {
    const parsed = parseTaskEdit({
      task: 7,
      title: "  Fix   retry\nbackoff ",
      details: "  Add jitter and cap at 30s  ",
      approvePlan: false,
      model: "anthropic/claude-opus-4-6",
      thinkingLevel: "medium",
      start: true,
    });
    expect(parsed).toEqual({
      task: 7,
      title: "Fix retry backoff",
      details: "Add jitter and cap at 30s",
      images: [],
      approvePlan: false,
      model: "anthropic/claude-opus-4-6",
      thinkingLevel: "medium",
      start: true,
    });
  });

  test("rejects invalid fields", () => {
    expect(() => parseTaskEdit({})).toThrow(/missing task/);
    expect(() => parseTaskEdit({ task: 1, title: "   " })).toThrow(/title cannot be empty/);
    expect(() => parseTaskEdit({ task: 1, thinkingLevel: "ultra" })).toThrow(/unknown thinking level/);
    expect(() => parseTaskEdit({ task: 1, approvePlan: "yes" })).toThrow(/approvePlan must be true or false/);
    expect(() => parseTaskEdit({ task: 1, start: 1 })).toThrow(/start must be true or false/);
  });
});

describe("startPrompt", () => {
  test("includes both title and additional context without duplicating identical text", () => {
    const withExtra = startPrompt(sampleTask({ title: "Clean up feature flag", details: "Also remove the legacy fallback in staging." }));
    expect(withExtra).toContain("I started T-42 from Relay: Clean up feature flag\n\nAlso remove the legacy fallback in staging.\n\n");

    const identical = startPrompt(sampleTask({ title: "Clean up feature flag", details: "Clean up feature flag" }));
    expect(identical).toContain("I started T-42 from Relay\n\nClean up feature flag\n\n");
    expect(identical).not.toContain("Clean up feature flag\n\nClean up feature flag");

    const titleOnly = startPrompt(sampleTask({ title: "Clean up feature flag", details: null }));
    expect(titleOnly).toContain("I started T-42 from Relay: Clean up feature flag\n\n");
  });
});
