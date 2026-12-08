import type { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import { readConversationText, type ConversationTurn } from "../server/messages.ts";
import { fileSize } from "../server/sessionFile.ts";
import { parsePaneTitle } from "../server/sessions.ts";
import { askModel } from "./askModel.ts";
import { jsonObject } from "./autoStatus.ts";
import { notifyBoardChanged } from "./boardEvents.ts";
import { liveSessions } from "./command.ts";
import { loadBoardConfig } from "./config.ts";
import { openBoardStore } from "./store.ts";
import {
  clearEmptyWorkstream,
  listTasks,
  retitleTask,
  saveTitleReview,
  taskPrs,
  taskRef,
  taskSessions,
  titleReviews,
  type Task,
  type TaskSession,
  type TitleReview,
} from "./taskStore.ts";

/**
 * Task titles, from creation through the life of a task.
 *
 * When you create a task on the board, relay names it right away from what you wrote, replacing a
 * stand-in title a few seconds later. Because requests often start vague ("unblock Sam" plus a chat
 * link, or dictated text with transcription errors), relay also reviews open tasks' titles in the
 * background until the session uncovers what the original request is actually about — then settles
 * the title so later sub-steps or side tangents never hijack it.
 */

const TITLE_CHARS = 72;
/** The model reads this much of what you wrote on initial naming; a title doesn't need the rest. */
const REQUEST_CHARS = 4000;
/** Budget for the start of a session's conversation when refining a vague title. */
const HEAD_CHARS = 8000;
const TURN_CHARS = 1000;

/** Give initial `nameTask` a minute on a brand-new task before background review steps in. */
const INITIAL_NAME_GRACE_MS = 60_000;
/** While an agent is actively working, re-check its title at most this often. */
const TITLE_WORKING_MIN_MS = 2 * 60_000;
/** Once a session stops, wait briefly so back-to-back writes settle before re-checking. */
const TITLE_IDLE_MIN_MS = 15_000;
/** How many tasks to review in one background pass, so a backlog doesn't starve workstream summaries. */
const TITLE_BATCH = 5;
/** Backoff for a single task whose model reply wasn't usable, so it doesn't retry every cycle. */
const BAD_REPLY_BACKOFF_MS = 5 * 60_000;

const SYSTEM_PROMPT = "You name tasks on a task board. Answer only from what you're given, never use tools, and reply with only the title.";

function clip(text: string, max: number): string {
  const trimmed = text.trim();
  return trimmed.length <= max ? trimmed : `${trimmed.slice(0, max - 1).trimEnd()}…`;
}

function oneLine(text: string, max: number): string {
  return clip(text.replace(/\s+/g, " "), max);
}

/**
 * The card's title until the model names it: the first line of what you wrote, skipping leading
 * bare URLs (like a pasted Slack or PR link) when there's prose after them.
 */
export function provisionalTitle(request: string): string {
  const lines = request.split("\n").map((line) => line.trim()).filter(Boolean);
  for (const line of lines) {
    const withoutUrls = line.replace(/https?:\/\/\S+/gi, "").trim();
    if (withoutUrls) return oneLine(withoutUrls, TITLE_CHARS);
  }
  return oneLine(lines[0] ?? "", TITLE_CHARS);
}

export function titlePrompt(request: string): string {
  return (
    "Someone wrote this request for an AI coding agent. Write the title of its card on their task board.\n\n" +
    "- Say what's actually being worked on so someone reading ONLY this title a day later knows what it is without clicking in.\n" +
    "- Plain English, under 65 characters, like \"Fix login timeout in staging\" or \"Review billing#42 retry logic\".\n" +
    "- Sentence case, no quotes, no trailing period. Keep concrete names that matter (service, component, repo, PR, bug, person); drop filler like \"please\" or \"can you\".\n" +
    "- The request may be dictated, with transcription mistakes: title what they meant.\n\n" +
    `The request:\n<request>\n${request.slice(0, REQUEST_CHARS)}\n</request>\n\nReply with only the title.`
  );
}

/** Reads the model's title; null when its reply isn't one. */
export function parseTitle(reply: string): string | null {
  const line = reply.split("\n").find((candidate) => candidate.trim());
  if (!line) return null;
  const title = line
    .trim()
    .replace(/^title:\s*/i, "")
    .replace(/^["'`*]+|["'`*]+$/g, "")
    .replace(/\.$/, "")
    .trim();
  return title ? oneLine(title, TITLE_CHARS) : null;
}

/**
 * Names a task made on the board from what you wrote, replacing its stand-in title. Failures only
 * leave the stand-in, so they're logged rather than raised (and background refinement recovers it).
 */
export async function nameTask(taskId: number, request: string, provisional: string): Promise<void> {
  try {
    const title = parseTitle(await askModel(titlePrompt(request), loadBoardConfig().autoStatus.model, SYSTEM_PROMPT));
    if (!title) {
      console.error(`titles: no usable title for ${taskRef(taskId)}`);
      return;
    }
    const db = openBoardStore();
    try {
      if (retitleTask(db, taskId, provisional, title)) {
        console.log(`titles: named ${taskRef(taskId)} "${title}"`);
        notifyBoardChanged({ wakeWorkstreams: true });
      }
    } finally {
      db.close();
    }
  } catch (error) {
    console.error(`titles: naming ${taskRef(taskId)} failed`, error);
  }
}

// Background title refinement

export type TitleDecision =
  | { keep: true; settled: boolean }
  | { keep: false; title: string; settled: boolean };

/**
 * Formats the start of a session's conversation for title review — where the user stated the
 * request and the agent read links or uncovered what a vague request is actually about. Later turns
 * are intentionally omitted so sub-steps or side tangents don't rewrite the task's title.
 */
export function renderTitleTranscript(turns: ConversationTurn[]): string {
  const lines = turns.map((turn) => `${turn.role === "user" ? "USER" : "AGENT"}: ${clip(turn.text, TURN_CHARS)}`);
  if (lines.length === 0) return "";

  const head: string[] = [];
  let headSize = 0;
  for (const line of lines) {
    if (head.length > 0 && headSize + line.length + 1 > HEAD_CHARS) break;
    head.push(line);
    headSize += line.length + 1;
  }
  if (head.length === lines.length) return head.join("\n");
  return [...head, "… (later turns omitted) …"].join("\n");
}

/** Fingerprint of everything a title review looks at, so unchanged tasks cost zero model calls. */
export function titleBasis(task: Task, prs: string[], sessionSizes: Array<[string, number]>): string {
  const payload = JSON.stringify([
    task.title,
    task.details ?? "",
    task.plan ?? "",
    prs,
    sessionSizes,
  ]);
  return createHash("sha256").update(payload).digest("hex").slice(0, 16);
}

export function titleReviewPrompt(task: Task, prs: string[], transcript: string): string {
  const sections: string[] = [`Current title: ${task.title}`, `Stage: ${task.stage}`];
  if (task.details) sections.push(`What the user asked for:\n${clip(task.details, 1500)}`);
  if (prs.length > 0) sections.push(`Linked PRs: ${prs.join(", ")}`);
  if (task.plan) sections.push(`Plan:\n${clip(task.plan, 1500)}`);
  if (transcript) sections.push(`Session start:\n${transcript}`);
  else if (!task.details && task.status) sections.push(`Initial status: ${task.status}`);

  return `Someone juggles many tasks at once on a task board, each worked on by an AI agent. Decide whether this task's title clearly names the OVERALL goal the user created this task for, so they recognize it days later without clicking in or remembering a chat link.

${sections.join("\n\n")}

Rules:
- Anchor to the original task scope ("What the user asked for", linked PRs, and the start of the session). A task's title names the overall project or goal — NEVER a single sub-step (writing a doc, fixing CI, tweaking config, drafting a flag) or a side tangent / rabbit hole that came up during the session.
- Reply {"keep": true} when the current title ALREADY names the concrete overall subject (specific service, component, repo/PR, bug, feature, or topic) of the original request. Keep clear titles stable — never rewrite one just to rephrase it, never narrow a broader project title to a smaller piece of work or a tangent, and never put transient status (like "waiting on review", "CI running", or "blocked by freeze") in the title.
- Reply {"keep": true, "still_vague": true} when the current title is still vague, generic, or a raw URL/prompt, AND the context so far hasn't uncovered what the original request is actually about yet (so relay should check again later).
- Reply {"keep": false, "title": "..."} ONLY when the current title:
  - is vague or generic (like "Unblock Sam and root-cause the issue", "Review PR and stamp if approved", "Help Alex with his request", "Investigate feature flag issue", "Unblock people in Slack thread"),
  - has dictation/transcription typos that the session clarified,
  - is a raw/clipped prompt or URL, or
  - clearly misstated the original request before the session uncovered what that request was really about.
  Include "still_vague": true alongside "keep": false only if even the upgraded title is still missing the specific subject.
- When writing a new title:
  - Name the concrete action AND the specific subject of the overall task (service, component, repo/PR, bug, feature, or topic; include a person's name when helping, unblocking, or reviewing their work).
  - Examples of good upgrades:
    - "Unblock Sam and root-cause the issue" → "Fix local dev auth allowlist blocking Sam"
    - "Review PR and stamp if approved" → "Review acme/billing#42 retry logic"
    - "Help Alex with his request" → "Deploy cache config to EU staging for Alex"
  - Plain English, sentence case, under 65 characters, no quotes, no trailing period, no task IDs (like T-12), no current status.

Reply with only a JSON object: {"keep": true}, {"keep": true, "still_vague": true}, or {"keep": false, "title": "..."}.`;
}

/** Reads the model's title decision; null when unusable. */
export function parseTitleDecision(reply: string, currentTitle: string): TitleDecision | null {
  const answer = jsonObject(reply);
  if (!answer || typeof answer.keep !== "boolean") return null;
  const settled = answer.still_vague !== true;
  if (answer.keep) return { keep: true, settled };
  if (typeof answer.title !== "string") return null;
  const title = parseTitle(answer.title);
  if (!title) return null;
  if (title === currentTitle) return { keep: true, settled };
  return { keep: false, title, settled };
}

/** Whether an open task's title is ready to be reviewed right now. */
export function isTitleReviewDue(
  task: Task,
  review: TitleReview | undefined,
  basis: string,
  now: Date,
  state: { working: boolean; hasActivity: boolean; isProvisional: boolean },
): boolean {
  if (task.stage === "done" || task.titleLocked || review?.settled) return false;
  if (!state.hasActivity) {
    // Wait for initial `nameTask` on brand-new ideas; only step in later if it still has a raw stand-in title.
    if (!state.isProvisional) return false;
    if (now.getTime() - Date.parse(task.createdAt) < INITIAL_NAME_GRACE_MS) return false;
  }
  if (!review) return true;
  if (review.basis === basis) return false;
  const minMs = state.working ? TITLE_WORKING_MIN_MS : TITLE_IDLE_MIN_MS;
  return now.getTime() - Date.parse(review.at) >= minMs;
}

/** Picks the session most relevant to a task: its newest active session, else its newest linked one. */
function pickPrimarySession(taskId: number, sessions: TaskSession[], currentBySession: Map<string, number>): string | null {
  const linked = sessions.filter((link) => link.taskId === taskId);
  if (linked.length === 0) return null;
  const onTask = linked.filter((link) => currentBySession.get(link.sessionFile) === taskId);
  return (onTask.at(-1) ?? linked.at(-1))!.sessionFile;
}

async function defaultWorkingSessions(): Promise<Set<string>> {
  const working = new Set<string>();
  try {
    for (const [file, pane] of await liveSessions()) {
      if (parsePaneTitle(pane.title, pane.cwd).status === "working") working.add(file);
    }
  } catch {
    // tmux unavailable: treat sessions as idle so refinement still works on saved logs.
  }
  return working;
}

export interface RefineTitleDeps {
  readText?: (file: string) => Promise<ConversationTurn[]>;
  statSize?: (file: string) => Promise<number>;
  workingSessions?: () => Promise<Set<string>>;
}

const badReplyUntil = new Map<number, number>();

/**
 * Reviews open tasks whose context grew (or that have never been reviewed) and upgrades vague,
 * garbled, or drifted titles from their session conversation, status, plan, and linked PRs.
 */
export async function refineTaskTitles(
  db: Database,
  ask: (prompt: string) => Promise<string>,
  now: Date,
  deps: RefineTitleDeps = {},
): Promise<void> {
  const readText = deps.readText ?? readConversationText;
  const statSize = deps.statSize ?? fileSize;
  const working = await (deps.workingSessions ?? defaultWorkingSessions)();

  const tasks = listTasks(db).filter((task) => task.stage !== "done" && !task.titleLocked);
  if (tasks.length === 0) return;

  const sessions = taskSessions(db);
  const currentBySession = new Map<string, number>();
  for (const link of sessions) currentBySession.set(link.sessionFile, link.taskId);

  const prsByTask = new Map<number, string[]>();
  for (const [ref, pr] of taskPrs(db)) {
    prsByTask.set(pr.taskId, [...(prsByTask.get(pr.taskId) ?? []), ref]);
  }
  for (const refs of prsByTask.values()) refs.sort();

  const reviews = titleReviews(db);

  interface Candidate {
    task: Task;
    prs: string[];
    sessionFile: string | null;
    sessionSizes: Array<[string, number]>;
    basis: string;
    hasNonSessionActivity: boolean;
    isProvisional: boolean;
  }

  const due: Candidate[] = [];
  for (const task of tasks) {
    if (now.getTime() < (badReplyUntil.get(task.id) ?? 0)) continue;
    const sessionFile = pickPrimarySession(task.id, sessions, currentBySession);
    const size = sessionFile ? await statSize(sessionFile) : 0;
    const sessionSizes: Array<[string, number]> = sessionFile ? [[sessionFile, size]] : [];
    const prs = prsByTask.get(task.id) ?? [];
    const hasNonSessionActivity = Boolean(task.status || task.plan || prs.length > 0);
    const hasActivity = hasNonSessionActivity || size > 0;
    const isProvisional = Boolean(task.details && task.title === provisionalTitle(task.details));
    const basis = titleBasis(task, prs, sessionSizes);
    const isWorking = sessionFile !== null && working.has(sessionFile);
    if (!isTitleReviewDue(task, reviews.get(task.id), basis, now, { working: isWorking, hasActivity, isProvisional })) continue;
    due.push({ task, prs, sessionFile, sessionSizes, basis, hasNonSessionActivity, isProvisional });
  }

  if (due.length === 0) return;

  let reviewed = 0;
  let anyChanged = false;
  let moreDue = false;
  const at = now.toISOString();

  for (const candidate of due) {
    if (reviewed >= TITLE_BATCH) {
      moreDue = true;
      break;
    }
    const turns = candidate.sessionFile ? await readText(candidate.sessionFile).catch(() => []) : [];
    const hasAssistantReply = turns.some((turn) => turn.role === "assistant");
    // A brand-new session that only has the initial prompt (no agent reply yet) hasn't uncovered anything new.
    if (!hasAssistantReply && !candidate.hasNonSessionActivity && !candidate.isProvisional) continue;

    reviewed++;
    const transcript = renderTitleTranscript(turns);
    const reply = await ask(titleReviewPrompt(candidate.task, candidate.prs, transcript));
    const decision = parseTitleDecision(reply, candidate.task.title);
    if (!decision) {
      console.error(`titles: no usable review answer for ${taskRef(candidate.task.id)}: ${reply.trim().slice(0, 200)}`);
      badReplyUntil.set(candidate.task.id, now.getTime() + BAD_REPLY_BACKOFF_MS);
      continue;
    }
    badReplyUntil.delete(candidate.task.id);

    if (decision.keep) {
      saveTitleReview(db, candidate.task.id, candidate.basis, at, decision.settled);
      continue;
    }

    if (retitleTask(db, candidate.task.id, candidate.task.title, decision.title, { recordEvent: true, auto: true, at })) {
      clearEmptyWorkstream(db, candidate.task.id);
      const finalBasis = titleBasis({ ...candidate.task, title: decision.title }, candidate.prs, candidate.sessionSizes);
      saveTitleReview(db, candidate.task.id, finalBasis, at, decision.settled);
      console.log(`titles: refined ${taskRef(candidate.task.id)} "${candidate.task.title}" → "${decision.title}"`);
      anyChanged = true;
    }
  }

  if (anyChanged || moreDue) notifyBoardChanged({ wakeWorkstreams: moreDue });
}
