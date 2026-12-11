import { parsePaneTitle } from "../server/sessions.ts";
import type { Pane } from "../tmux.ts";
import { notifyBoardChanged } from "./boardEvents.ts";
import { describeOwner, liveSessions, sourceFor } from "./command.ts";
import { loadBoardConfig, type BoardConfig } from "./config.ts";
import { judgeComments, openFeedback, type FeedbackItem } from "./feedback.ts";
import { fetchPullRequest, type PullRequest } from "./github.ts";
import {
  agentReviewState,
  approvalState,
  ciState,
  laneFor,
  mergeBlocker,
  REQUEST_MAX_AGE_MS,
  requestProgress,
  stepResultState,
  type BoardCard,
  type CardOwner,
} from "./lanes.ts";
import { prOwners, scanSessions } from "./owners.ts";
import { addressFeedbackPrompt, fixCiPrompt, promptSession, releaseSession, reviewPrompt, tryReserveSession } from "./serve.ts";
import {
  AGENT_ACTIONS,
  agentRequests,
  agentReviewSkips,
  approvalAsks,
  commentVerdicts,
  latestAgentReviews,
  latestCiFixes,
  latestFeedbackFixes,
  openBoardStore,
  recordAgentRequest,
  releaseAutoPrAction,
  tryClaimAutoPrAction,
  type AgentRequests,
  type AgentReview,
  type ApprovalAsk,
  type AutoPrAction,
  type CiFix,
  type FeedbackFix,
} from "./store.ts";
import { currentTask, followsSession, getTask, linkSessionPrs, reportTask, taskPrs, type Task } from "./taskStore.ts";

/** Rolling window for the per-PR automatic-action attempt cap. */
export const AUTO_PR_WINDOW_MS = 2 * 60 * 60 * 1000;
/** Only auto-trigger for PRs active within this window, so stale PRs from days ago never wake up on startup. */
export const AUTO_PR_MAX_AGE_MS = REQUEST_MAX_AGE_MS;
/** Background check cadence for open PRs owned by live sessions when no board window is open. */
export const AUTO_PR_POLL_MS = 60_000;

/** Only trusted repo collaborators can trigger unattended feedback-addressing prompts. */
const TRUSTED_ASSOCIATIONS: Record<string, true> = { OWNER: true, MEMBER: true, COLLABORATOR: true };

export type AutoPrDecision =
  | { action: "address-feedback"; targetKey: string; feedback: FeedbackItem[] }
  | { action: "review"; targetKey: string; existingFindings: number }
  | { action: "fix-ci"; targetKey: string };

export interface AutoPrDecisionInput {
  pr: PullRequest;
  config: Pick<BoardConfig, "gateChecks" | "autoPr">;
  review?: AgentReview;
  ciFix?: CiFix;
  feedbackFix?: FeedbackFix;
  feedback: FeedbackItem[];
  reviewSkipped: boolean;
  requests?: AgentRequests;
  asks: ApprovalAsk[];
  live: CardOwner["live"];
  now: Date;
}

/** Deterministic key for the current open human-feedback items on a PR. */
export function feedbackFingerprint(items: FeedbackItem[]): string {
  return items
    .map((item) => `${item.kind}:${item.url}:${item.at}`)
    .toSorted()
    .join("|");
}

/** Deterministic key for the failing non-gate checks on a PR's head commit. */
export function ciFailureTargetKey(pr: PullRequest, gateChecks: string[]): string {
  const failed = pr.checks
    .filter((check) => !gateChecks.includes(check.name) && check.state === "failed")
    .map((check) => check.name)
    .toSorted();
  return failed.length ? `${pr.headSha}|${failed.join(",")}` : pr.headSha;
}

/** Whether `repo` matches at least one configured source (or a wildcard source with no `org`). */
export function repoInSources(config: Pick<BoardConfig, "sources">, repo: string): boolean {
  if (config.sources.length === 0) return true;
  const owner = repo.split("/")[0]?.toLowerCase();
  return config.sources.some((source) => !source.org || source.org.toLowerCase() === owner);
}

function isRecent(iso: string | null | undefined, now: Date): boolean {
  if (!iso) return false;
  const ms = Date.parse(iso);
  return Number.isFinite(ms) && now.getTime() - ms <= AUTO_PR_MAX_AGE_MS;
}

/** Confirmed idle omp TUI pane (title starts with omp's `π` prefix and status is idle). */
function isConfirmedIdleOmpPane(pane: Pane | undefined): boolean {
  return Boolean(pane && pane.title.trim().startsWith("π") && parsePaneTitle(pane.title, pane.cwd).status === "idle");
}

/**
 * Whether a task state allows proactive PR follow-up. Paused, shipped, delivered, plan-awaiting,
 * or explicitly agent-blocked-on-me tasks are left alone.
 */
export function sessionCanAutoPr(task: Task | null): boolean {
  if (!task) return true;
  if (task.review || !followsSession(task)) return false;
  // Respect an explicit `relay task update --blocked-on me` from the agent itself.
  if (task.blockedOn === "me" && task.autoReportedAt === null) return false;
  return true;
}

/**
 * Checks whether a session may run proactive follow-up on `prTask` while currently on `sessionTask`.
 * If the PR belongs to a task and the session has moved on to a different active task, don't hijack it.
 */
export function taskStateAllowsAutoPr(prTask: Task | null, sessionTask: Task | null): boolean {
  if (prTask) {
    if (!sessionCanAutoPr(prTask)) return false;
    if (sessionTask && sessionTask.id !== prTask.id && followsSession(sessionTask)) return false;
    return true;
  }
  return sessionCanAutoPr(sessionTask);
}

/**
 * Returns every eligible proactive PR action for `pr` in priority order:
 * trusted human feedback (`address-feedback`) → agent review (`review`) → failing CI (`fix-ci`).
 * Returning all eligible actions lets the caller fall through to the next action if an earlier one
 * was already claimed or hit its attempt cap.
 */
export function decideAutoPrActions(input: AutoPrDecisionInput): AutoPrDecision[] {
  const { pr, config, review, ciFix, feedbackFix, feedback, reviewSkipped, requests, asks, live, now } = input;
  if (!config.autoPr.enabled) return [];
  if (pr.state !== "OPEN" || pr.isDraft) return [];
  if (live?.status !== "idle") return [];

  const approval = approvalState(pr, asks);
  const progress = requestProgress(requests, { mergedAt: pr.mergedAt, review, ciFix, feedbackFix, approval }, live, now);
  if (AGENT_ACTIONS.some((action) => progress[action] === "running")) return [];

  const ci = ciState(pr.checks, config.gateChecks);
  const agentReview = agentReviewState(pr, review);
  const card: BoardCard = {
    pr,
    ci,
    mergeBlocker: mergeBlocker(pr, config.gateChecks),
    agentReview,
    agentReviewSkippedAt: reviewSkipped ? "skipped" : null,
    ciFix: stepResultState(pr, ciFix),
    feedback,
    feedbackFix: stepResultState(pr, feedbackFix),
    approval,
    requests: progress,
  };
  const lane = laneFor(card);
  const decisions: AutoPrDecision[] = [];

  if (config.autoPr.addressFeedback && lane === "changes-requested" && feedback.length > 0) {
    const trusted = feedback.filter((item) => item.authorAssociation !== undefined && TRUSTED_ASSOCIATIONS[item.authorAssociation] === true);
    if (trusted.length > 0) {
      const newestFeedbackAt = trusted.map((item) => item.at).toSorted().at(-1) ?? "";
      const alreadyAddressed = card.feedbackFix.status !== "not-run" && !card.feedbackFix.stale && card.feedbackFix.recordedAt >= newestFeedbackAt;
      if (!alreadyAddressed && isRecent(newestFeedbackAt, now)) {
        decisions.push({ action: "address-feedback", targetKey: feedbackFingerprint(trusted), feedback: trusted });
      }
    }
  }

  const prRecent = isRecent(pr.headCommittedAt, now) || isRecent(pr.updatedAt, now);

  if (config.autoPr.review && lane === "agent-review" && !reviewSkipped && prRecent) {
    const existingFindings = agentReview.status === "findings" && !agentReview.stale ? agentReview.findings : 0;
    decisions.push({ action: "review", targetKey: pr.headSha, existingFindings });
  }

  if (config.autoPr.fixCi && ci === "failed" && prRecent) {
    const blockedByNotFixed = ciFix !== undefined && ciFix.headSha === pr.headSha && ciFix.verdict === "not-fixed";
    if (!blockedByNotFixed) {
      decisions.push({ action: "fix-ci", targetKey: ciFailureTargetKey(pr, config.gateChecks) });
    }
  }

  return decisions;
}

/** Highest-priority proactive action for `pr`, or null if none apply. */
export function decideAutoPrAction(input: AutoPrDecisionInput): AutoPrDecision | null {
  return decideAutoPrActions(input)[0] ?? null;
}

/** PRs already seen merged in this server process (terminal state), so the background monitor skips them. */
const mergedPrs = new Set<string>();
/** Last time the PR monitor checked open PRs (including via liveBoard GitHub refreshes). */
let lastMonitorCheckAt = 0;

function autoTaskStatus(action: AutoPrAction, repo: string, number: number): string {
  const ref = `${repo.split("/")[1] ?? repo}#${number}`;
  if (action === "review") return `Auto-reviewing ${ref}`;
  if (action === "fix-ci") return `Auto-fixing CI on ${ref}`;
  return `Auto-addressing feedback on ${ref}`;
}

function autoPromptFor(url: string, decision: AutoPrDecision, config: Pick<BoardConfig, "autoPr">): string {
  if (decision.action === "review") {
    return reviewPrompt(url, { auto: true, existingFindings: decision.existingFindings, fixCi: config.autoPr.fixCi });
  }
  if (decision.action === "fix-ci") return fixCiPrompt(url, { auto: true });
  return addressFeedbackPrompt(url, { feedback: decision.feedback }, { auto: true });
}

/**
 * Evaluates a list of live PRs against their owning live idle sessions, triggering at most one
 * proactive action per session.
 */
async function evaluatePrs(
  prs: PullRequest[],
  live: Map<string, Pane>,
  config: BoardConfig,
  options: { onlySession?: string; stillCurrent?: () => Promise<boolean> } = {},
): Promise<boolean> {
  if (!config.autoPr.enabled || prs.length === 0) return false;
  const now = new Date();
  const db = openBoardStore();
  let owners;
  let reviews;
  let ciFixes;
  let feedbackFixes;
  let verdicts;
  let requests;
  let skips;
  let asks;
  let linkedPrs;
  try {
    owners = prOwners(db);
    reviews = latestAgentReviews(db);
    ciFixes = latestCiFixes(db);
    feedbackFixes = latestFeedbackFixes(db);
    verdicts = commentVerdicts(db);
    requests = agentRequests(db);
    skips = agentReviewSkips(db);
    asks = approvalAsks(db);
    linkedPrs = taskPrs(db);
  } finally {
    db.close();
  }

  let triggeredAny = false;
  const triggeredSessions = new Set<string>();
  const ordered = prs.toSorted((a, b) => b.updatedAt.localeCompare(a.updatedAt));

  for (const pr of ordered) {
    const key = `${pr.repo}#${pr.number}`;
    if (pr.state === "MERGED") {
      mergedPrs.add(key);
      continue;
    }
    if (pr.state !== "OPEN" || !repoInSources(config, pr.repo)) continue;
    const owner = owners.get(key);
    if (!owner) continue;
    if (options.onlySession && owner.sessionFile !== options.onlySession) continue;
    if (triggeredSessions.has(owner.sessionFile)) continue;

    if (!isConfirmedIdleOmpPane(live.get(owner.sessionFile))) continue;
    const cardOwner = describeOwner(owner, live);
    if (cardOwner.live?.status !== "idle") continue;

    const decisions = decideAutoPrActions({
      pr,
      config,
      review: reviews.get(key),
      ciFix: ciFixes.get(key),
      feedbackFix: feedbackFixes.get(key),
      feedback: openFeedback(pr, verdicts),
      reviewSkipped: skips.has(key),
      requests: requests.get(key),
      asks: asks.get(key) ?? [],
      live: cardOwner.live,
      now,
    });
    if (decisions.length === 0) continue;

    if (!tryReserveSession(owner.sessionFile)) continue;
    try {
      if (options.stillCurrent && !(await options.stillCurrent())) continue;
      // Re-check live pane status right before claiming so we never paste into a busy or asking tab.
      const freshLive = await liveSessions();
      if (!isConfirmedIdleOmpPane(freshLive.get(owner.sessionFile))) continue;
      const freshOwner = describeOwner(owner, freshLive);
      if (freshOwner.live?.status !== "idle") continue;

      const at = new Date().toISOString();
      const store = openBoardStore();
      let targetTaskId: number | null = null;
      let chosen: AutoPrDecision | null = null;
      try {
        const prTaskId = linkedPrs.get(key)?.taskId ?? null;
        const sessionTaskId = currentTask(store, owner.sessionFile);
        const prTask = prTaskId === null ? null : getTask(store, prTaskId);
        const sessionTask = sessionTaskId === null ? null : getTask(store, sessionTaskId);
        if (!taskStateAllowsAutoPr(prTask, sessionTask)) continue;
        targetTaskId = prTask?.id ?? sessionTask?.id ?? null;

        for (const candidate of decisions) {
          const claimed = tryClaimAutoPrAction(store, {
            repo: pr.repo,
            number: pr.number,
            action: candidate.action,
            targetKey: candidate.targetKey,
            triggeredAt: at,
            maxAttempts: config.autoPr.maxAttempts,
            windowMs: AUTO_PR_WINDOW_MS,
          });
          if (claimed) {
            chosen = candidate;
            break;
          }
        }
      } finally {
        store.close();
      }
      if (!chosen) continue;

      const url = `https://github.com/${pr.repo}/pull/${pr.number}`;
      const name = freshOwner.title || "the session";
      try {
        await promptSession(owner.sessionFile, freshOwner.live, name, autoPromptFor(url, chosen, config));
      } catch (error) {
        const rollback = openBoardStore();
        try {
          releaseAutoPrAction(rollback, pr.repo, pr.number, chosen.action, chosen.targetKey);
        } finally {
          rollback.close();
        }
        console.error(`auto-pr: couldn't prompt "${name}" for ${chosen.action} on ${key}:`, error);
        continue;
      }

      const after = new Date().toISOString();
      const record = openBoardStore();
      try {
        record
          .transaction(() => {
            recordAgentRequest(record, pr.repo, pr.number, chosen.action, after, pr.headSha);
            // Re-read the task so we never reopen one the user shipped or paused during delivery.
            const freshTask = targetTaskId === null ? null : getTask(record, targetTaskId);
            if (freshTask && followsSession(freshTask)) {
              reportTask(record, freshTask.id, { stage: "doing", status: autoTaskStatus(chosen.action, pr.repo, pr.number), blocked: null, auto: true, at: after });
            }
          })
          .immediate();
      } finally {
        record.close();
      }
      notifyBoardChanged({ wakeWorkstreams: true });
      console.log(`auto-pr: started ${chosen.action} on ${key} in "${name}"`);
      triggeredSessions.add(owner.sessionFile);
      triggeredAny = true;
    } finally {
      releaseSession(owner.sessionFile);
    }
  }
  return triggeredAny;
}

/**
 * Immediate post-stop check called by watcher.ts when a session settles idle. Links any PR the
 * session just opened, checks its live GitHub state, and proactively kicks off a review / CI fix /
 * feedback fix when warranted. Returns true if an automatic follow-up was started.
 */
export async function checkSessionAutoPr(
  sessionFile: string,
  options: { stillCurrent?: () => Promise<boolean> } = {},
): Promise<boolean> {
  const config = loadBoardConfig();
  if (!config.autoPr.enabled) return false;

  const live = await liveSessions();
  if (!isConfirmedIdleOmpPane(live.get(sessionFile))) return false;

  const db = openBoardStore();
  let owned;
  try {
    scanSessions(db);
    linkSessionPrs(db, new Date().toISOString());
    owned = [...prOwners(db).values()].filter(
      (owner) => owner.sessionFile === sessionFile && !mergedPrs.has(`${owner.repo}#${owner.number}`) && repoInSources(config, owner.repo),
    );
  } finally {
    db.close();
  }
  if (owned.length === 0) return false;

  const fetched = await Promise.all(
    owned.map((owner) => fetchPullRequest(sourceFor(config, owner.repo), owner.repo, owner.number, { checks: true }).catch(() => null)),
  );
  const prs = fetched.filter((pr): pr is PullRequest => pr !== null);
  for (const pr of prs) {
    if (pr.state === "MERGED") mergedPrs.add(`${pr.repo}#${pr.number}`);
  }
  const open = prs.filter((pr) => pr.state === "OPEN");
  if (open.length === 0) return false;
  judgeComments(open.filter((pr) => !pr.isDraft));
  return evaluatePrs(open, live, config, { onlySession: sessionFile, stillCurrent: options.stillCurrent });
}

/**
 * Checks fresh GitHub PRs (e.g., from liveBoard's refresh) against live idle sessions so CI
 * failures and new reviewer feedback trigger automatically without duplicate GitHub calls.
 */
export async function checkBoardAutoPr(prs: PullRequest[]): Promise<void> {
  lastMonitorCheckAt = Date.now();
  const config = loadBoardConfig();
  if (!config.autoPr.enabled || prs.length === 0) return;
  const live = await liveSessions();
  if (live.size === 0) return;
  await evaluatePrs(prs, live, config);
}

/**
 * Background PR monitor: catches CI failures and human review feedback for live sessions even when
 * no Relay window is open. Skips polling when liveBoard already refreshed GitHub recently.
 */
export function startAutoPrMonitor(): void {
  let running = false;
  const tick = async () => {
    if (running) return;
    const config = loadBoardConfig();
    if (!config.autoPr.enabled) return;
    if (Date.now() - lastMonitorCheckAt < AUTO_PR_POLL_MS - 5_000) return;

    running = true;
    try {
      const live = await liveSessions();
      const idleFiles = new Set(
        [...live.entries()]
          .filter(([, pane]) => isConfirmedIdleOmpPane(pane))
          .map(([file]) => file),
      );
      if (idleFiles.size === 0) return;

      const db = openBoardStore();
      let candidates;
      try {
        scanSessions(db);
        linkSessionPrs(db, new Date().toISOString());
        candidates = [...prOwners(db).values()].filter(
          (owner) => idleFiles.has(owner.sessionFile) && !mergedPrs.has(`${owner.repo}#${owner.number}`) && repoInSources(config, owner.repo),
        );
      } finally {
        db.close();
      }
      if (candidates.length === 0) return;

      lastMonitorCheckAt = Date.now();
      const fetched = await Promise.all(
        candidates.map((owner) => fetchPullRequest(sourceFor(config, owner.repo), owner.repo, owner.number, { checks: true }).catch(() => null)),
      );
      const prs = fetched.filter((pr): pr is PullRequest => pr !== null);
      for (const pr of prs) {
        if (pr.state === "MERGED") mergedPrs.add(`${pr.repo}#${pr.number}`);
      }
      const open = prs.filter((pr) => pr.state === "OPEN");
      if (open.length === 0) return;
      judgeComments(open.filter((pr) => !pr.isDraft));
      await evaluatePrs(open, live, config);
    } finally {
      running = false;
    }
  };
  setInterval(() => void tick().catch((error: unknown) => console.error("auto-pr: background check failed", error)), AUTO_PR_POLL_MS).unref();
}
