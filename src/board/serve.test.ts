import { describe, expect, test } from "bun:test";
import type { IncomingMessage } from "node:http";
import { approvalState } from "./lanes.ts";
import { addressFeedbackPrompt, askApprovalPrompt, bumpPrompt, fixCiPrompt, isAllowedBoardRequest, readActionBody, reviewPrompt, runBoardAction, showSession } from "./serve.ts";
import type { ApprovalAsk } from "./store.ts";

function request(remoteAddress: string, host: string): IncomingMessage {
  return { socket: { remoteAddress }, headers: { host } } as unknown as IncomingMessage;
}

test("this computer, LAN, and Tailscale reach the board", () => {
  expect(isAllowedBoardRequest(request("127.0.0.1", "localhost:7878"))).toBe(true);
  expect(isAllowedBoardRequest(request("::ffff:127.0.0.1", "127.0.0.1:7878"))).toBe(true);
  expect(isAllowedBoardRequest(request("::1", "[::1]:7878"))).toBe(true);
  expect(isAllowedBoardRequest(request("192.168.1.20", "192.168.1.10:7878"))).toBe(true);
  expect(isAllowedBoardRequest(request("100.101.102.103", "my-mac.tail1234.ts.net:7878"))).toBe(true);
  expect(isAllowedBoardRequest(request("fd7a:115c:a1e0::1", "[fd7a:115c:a1e0::2]:7878"))).toBe(true);
});

test("public addresses and DNS-rebound loopback requests are refused", () => {
  expect(isAllowedBoardRequest(request("203.0.113.5", "localhost:7878"))).toBe(false);
  expect(isAllowedBoardRequest(request("127.0.0.1", "evil.example:7878"))).toBe(false);
});

test("an action the board doesn't have is refused", async () => {
  expect(await runBoardAction("deploy", "acme/api#1")).toEqual({ status: 404, message: "no such action: deploy" });
});

test.each(["open", "review", "merge", "fix-ci", "ask-approval", "bump"])("%s needs a session in charge of the PR", async (action) => {
  expect(await runBoardAction(action, "acme/api#1")).toEqual({ status: 404, message: "no omp session is in charge of acme/api#1" });
});

describe("the Slack steps' prompts", () => {
  const url = "https://github.com/acme/api/pull/1";
  const ask = (reviewer: string | null, channel: string | null): ApprovalAsk => ({
    repo: "acme/api",
    number: 1,
    reviewer,
    channel,
    askedAt: "2026-11-01T00:00:00Z",
    recordedAt: "2026-11-01T00:00:00Z",
    source: "drafted",
    bumpedAt: null,
    slackUrl: `https://acme.slack.com/archives/${reviewer ?? "old"}/p1`,
  });

  test("Ask for Approval names only the reviewers no ask went to yet, each to be asked in their own channel", () => {
    const approval = approvalState({ waitingOn: ["cache-team", "sre"], approvedBy: ["pat"], approvedFor: [] }, [ask("sre", "#sre")]);
    const prompt = askApprovalPrompt(url, { approval, approvedBy: ["pat"] });
    expect(prompt).toContain("It still waits on approval from cache-team, and the board has no ask for that reviewer yet: ask it.");
    expect(prompt).not.toContain("sre");
    expect(prompt).toContain("find the Slack channel where that team or person takes review requests");
    expect(prompt).toContain(`\`relay board approval ${url} --asked --for <reviewer> --channel <channel-name> --slack <link>\``);
    expect(prompt).toContain("never send or schedule");
  });

  test("with nobody listed, Ask for Approval has the session work out who, leaving out who approved or was asked", () => {
    const approval = approvalState({ waitingOn: [], approvedBy: ["pat"], approvedFor: [] }, [ask("sre", "#sre")]);
    const prompt = askApprovalPrompt(url, { approval, approvedBy: ["pat"] });
    expect(prompt).toContain("work out who from its required reviewers or CODEOWNERS");
    expect(prompt).toContain("leaving out anyone who approved already (pat) or was asked already (sre in #sre)");
  });

  test("Ask for Approval first looks for asks already sent, linking those it finds, and drafts only for the rest", () => {
    const approval = approvalState({ waitingOn: ["cache-team"], approvedBy: [], approvedFor: [] }, []);
    const prompt = askApprovalPrompt(url, { approval, approvedBy: [] });
    const search = prompt.indexOf("slack_search_public_and_private");
    const link = prompt.indexOf(`\`relay board approval ${url} --asked --existing --for <reviewer> --channel <channel-name> --slack <permalink>\``);
    const draft = prompt.indexOf(`\`relay board approval ${url} --asked --for <reviewer> --channel <channel-name> --slack <link>\``);
    // It searches for the PR both ways it's written: its URL, and repo#number.
    expect(prompt.slice(search)).toContain(url);
    expect(prompt.slice(search)).toContain("api#1");
    expect([search, link, draft].every((at) => at >= 0)).toBe(true);
    expect(search).toBeLessThan(link);
    expect(link).toBeLessThan(draft);
  });

  test("Bump lists each ask still waiting, and leaves out those whose reviewer approved", () => {
    const asks = [ask("cache-team", "#cache-team"), ask("infra", "#infra"), ask(null, null)];
    const approval = approvalState({ waitingOn: ["cache-team"], approvedBy: ["pat"], approvedFor: ["infra"] }, asks);
    const prompt = bumpPrompt(url, { approval, approvedBy: ["pat"] });
    expect(prompt).toContain("(1) the ask to cache-team in #cache-team, which the board has at https://acme.slack.com/archives/cache-team/p1");
    expect(prompt).toContain(`\`relay board approval ${url} --bumped --for cache-team --slack <permalink>\``);
    expect(prompt).toContain("(2) an ask from before the board noted who an ask was for");
    expect(prompt).toContain(`\`relay board approval ${url} --bumped --channel <channel-name> --slack <permalink>\``);
    expect(prompt).toContain("(leave out the asks to infra: they approved)");
    expect(prompt).not.toContain("--for infra");
  });

  test("Bump treats an ask found already sent as the message itself", () => {
    const found: ApprovalAsk = { ...ask("cache-team", "#cache-help"), source: "found", slackUrl: "https://acme.slack.com/archives/C1/p1793746643786509" };
    const prompt = bumpPrompt(url, { approval: approvalState({ waitingOn: ["cache-team"], approvedBy: [], approvedFor: [] }, [found]), approvedBy: [] });
    expect(prompt).toContain("which the board has at https://acme.slack.com/archives/C1/p1793746643786509 (found already sent");
    expect(prompt).toContain(`\`relay board approval ${url} --bumped --for cache-team --slack <permalink>\``);
    // A drafted ask isn't marked.
    expect(bumpPrompt(url, { approval: approvalState({ waitingOn: ["cache-team"], approvedBy: [], approvedFor: [] }, [ask("cache-team", "#cc")]), approvedBy: [] })).not.toContain("found already sent");
  });
});

describe("proactive review, fix-ci, and feedback prompts", () => {
  const url = "https://github.com/acme/api/pull/7";

  test("reviewPrompt instructs the agent to auto-fix actionable findings, re-review, and check CI", () => {
    const manual = reviewPrompt(url);
    expect(manual).toContain(`Run a reviewer agent on ${url}`);
    expect(manual).toContain("automatically fix them with new commits");
    expect(manual).toContain("never force-push or amend shared history");
    expect(manual).toContain(`relay board review ${url} --passed`);
    expect(manual).not.toContain("ask before changing any code");

    const auto = reviewPrompt(url, { auto: true });
    expect(auto).toContain("Relay automatically started an agent review");
    expect(auto).toContain(`Run a reviewer agent on ${url}`);

    const followUp = reviewPrompt(url, { auto: true, existingFindings: 2 });
    expect(followUp).toContain("reported 2 actionable findings on the current commit");
    expect(followUp).toContain("Address the actionable findings with new commits");

    const noCi = reviewPrompt(url, { auto: true, fixCi: false });
    expect(noCi).not.toContain("relay board ci-fix");
  });

  test("fixCiPrompt and addressFeedbackPrompt support auto triggers and re-review after code changes", () => {
    const ci = fixCiPrompt(url, { auto: true });
    expect(ci).toContain("Relay automatically started a CI fix");
    expect(ci).toContain("run a reviewer agent on the updated commit");

    const fb = addressFeedbackPrompt(url, { feedback: [] }, { auto: true });
    expect(fb).toContain("Relay automatically started addressing reviewer feedback");
    expect(fb).toContain("don't post anything on GitHub");
    expect(fb).toContain("run a reviewer agent on the updated commit");
  });
});

test("readActionBody preserves focusTerminal only when boolean", async () => {
  const stream = (body: unknown) =>
    ({
      async *[Symbol.asyncIterator]() {
        yield JSON.stringify(body);
      },
    }) as unknown as IncomingMessage;
  expect(await readActionBody(stream({ pr: "acme/api#1" }))).toEqual({ pr: "acme/api#1", focusTerminal: undefined });
  expect(await readActionBody(stream({ pr: "acme/api#1", focusTerminal: false }))).toEqual({ pr: "acme/api#1", focusTerminal: false });
  expect(await readActionBody(stream({ pr: "acme/api#1", focusTerminal: "no" }))).toEqual({ pr: "acme/api#1", focusTerminal: undefined });
});

describe("showSession", () => {
  test("marks the reply silent when the terminal showing the target session comes to the front", async () => {
    const selected: string[] = [];
    const raisedSessions: Array<string | undefined> = [];
    const result = await showSession("/tmp/s.jsonl", { windowId: "@1", sessionName: "omp" }, "Fix cache", {
      selectWindow: async (id) => {
        selected.push(id);
      },
      bringToFront: async (sessionName) => {
        raisedSessions.push(sessionName);
        return true;
      },
    });
    expect(selected).toEqual(["@1"]);
    expect(raisedSessions).toEqual(["omp"]);
    expect(result).toEqual({ status: 200, message: 'Switched relay to "Fix cache"', silent: true, openedSession: true });
  });

  test("keeps feedback with a hint when no terminal is attached or raising it fails", async () => {
    const notAttached = await showSession("/tmp/s.jsonl", { windowId: "@1", sessionName: "detached" }, "Fix cache", {
      selectWindow: async () => {},
      bringToFront: async () => false,
    });
    expect(notAttached).toEqual({
      status: 200,
      message: 'Switched relay to "Fix cache" — switch to your terminal; if Relay isn\'t open there, run `relay` to attach',
      silent: false,
      openedSession: true,
    });

    const raisedSessions: Array<string | undefined> = [];
    const reopened = await showSession("/tmp/s.jsonl", null, "Fix cache", {
      reopen: async () => ({ paneId: "%2", sessionName: "main" }),
      bringToFront: async (sessionName) => {
        raisedSessions.push(sessionName);
        throw new Error("open failed");
      },
    });
    expect(raisedSessions).toEqual(["main"]);
    expect(reopened).toEqual({
      status: 200,
      message: 'Reopened "Fix cache" in a new relay tab — switch to your terminal; if Relay isn\'t open there, run `relay` to attach',
      silent: false,
      openedSession: true,
      paneId: "%2",
    });
  });

  test("leaves external terminals alone when Relay's embedded terminal shows the session", async () => {
    let raised = false;
    const result = await showSession("/tmp/s.jsonl", { windowId: "@1", sessionName: "omp" }, "Fix cache", {
      focusTerminal: false,
      selectWindow: async () => {},
      bringToFront: async () => {
        raised = true;
        return true;
      },
    });
    expect(raised).toBe(false);
    expect(result).toEqual({ status: 200, message: 'Switched relay to "Fix cache"', silent: true, openedSession: true });
  });
});
