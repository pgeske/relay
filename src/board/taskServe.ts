import { existsSync } from "node:fs";
import type { IncomingMessage } from "node:http";
import { homedir } from "node:os";
import { THINKING_LEVELS, listModels, scanSessionFile, type ModelOption } from "../server/modelState.ts";
import { parsePaneTitle, type SessionStatus } from "../server/sessions.ts";
import { parseUploadedImages, saveUploadedImages, type UploadedImage } from "../server/uploads.ts";
import { killWindow, pasteText, type Pane } from "../tmux.ts";
import { nameTask, provisionalTitle } from "./autoTitle.ts";
import { notifyBoardChanged } from "./boardEvents.ts";
import { liveSessions } from "./command.ts";
import { loadBoardConfig } from "./config.ts";
import { readSessionHeader } from "./owners.ts";
import { isReviewLink, resumeReviewPrompt, reviewPrompt } from "./prReview.ts";
import { ActionError, SUMMARY_STYLE, modelArgs, openAgentTab, promptSession, showSession, type BoardActionResult } from "./serve.ts";
import { openBoardStore } from "./store.ts";
import { SESSION_ACTIONS, TASK_ACTIONS, primarySession, sessionsByTask, type SessionAction, type TaskAction, type TaskSessionLink } from "./taskBoard.ts";
import { readSessionInfo } from "./taskCommand.ts";
import { changeSessionModel } from "./modelSwitch.ts";
import {
  approvePlan,
  bumpTask,
  changeDependency,
  createTask,
  currentTask,
  deleteTask,
  dismissSession,
  followsSession,
  getTask,
  linkSession,
  markStarted,
  pauseTask,
  renameTask,
  reportTask,
  resumeTask,
  sendBack,
  taskRef,
  taskSessions,
  updateTask,
  type Task,
  type TaskSession,
} from "./taskStore.ts";
import { refreshWorkingSession } from "./watcher.ts";

/** A new task's details can run long, and its screenshots longer; anything past this isn't a task. */
const MAX_TASK_BODY_BYTES = 30 * 1024 * 1024;

/** How a session hands its task back: you look it over and ship it before it counts as done. */
const FINISH_ASK =
  "When it's finished, run `relay task done --summary -` with what you did and how you checked it (on stdin, through a heredoc): I look it over and ship it from the board before it counts as done. " +
  SUMMARY_STYLE;

/** How the board's prompts ask an agent to say what it stops for, so "Needs you" only shows when the user really has a move. */
const WAIT_ASK =
  "whenever you stop, say first what the task waits on: `relay task update --blocked-on me` only when nothing moves until I act, " +
  "`--blocked-on others` when it waits on people I can bump after 24h (reviewers, another team, an approval), " +
  "or `--blocked-on hold` when it waits on something unmovable I can't bump (a code freeze, a scheduled date, other tasks, CI, a rollout or bake).";
/** Proactive PR lifecycle guidance matching the user's `autoPr` config switches. */
function prReviewAsk(): string {
  const { autoPr } = loadBoardConfig();
  if (!autoPr.enabled || !autoPr.review) return "";
  const ciPart = autoPr.fixCi ? ", and check/fix failing CI" : "";
  return (
    "Whenever you open a non-draft PR (or push substantive updates to one), proactively run a reviewer agent on it, record the result with `relay board review`, " +
    `automatically fix actionable findings with new commits and re-review until it passes${ciPart} before stopping. `
  );
}

export function startPrompt(task: Task): string {
  if (task.review) return `${reviewPrompt(task)}\nFollow the relay skill for reporting: ${WAIT_ASK} ${FINISH_ASK}`;
  const plan = task.approvePlan
    ? "When you have a plan, record it with `relay task plan --summary -` (the plan on stdin, through a heredoc) and stop there: I approve it on the board before you carry it out."
    : "It skips plan approval: once you know what to do, go ahead and do it.";
  const details = task.details?.trim();
  const request = details
    ? details === task.title.trim()
      ? `\n\n${details}\n\n`
      : `: ${task.title}\n\n${details}\n\n`
    : `: ${task.title}\n\n`;
  return (
    `I started ${taskRef(task.id)} from Relay${request}` +
    `This session is on it already. Follow the Tasks section of the relay skill: relay keeps the card's stage and status current on its own, ` +
    `and ${WAIT_ASK} ` +
    `${prReviewAsk()}` +
    `${plan} ${FINISH_ASK}`
  );
}

function approvePrompt(task: Task): string {
  return `I approved your plan for ${taskRef(task.id)} in Relay. Go ahead and carry it out; ${WAIT_ASK} ${prReviewAsk()}${FINISH_ASK}`;
}

/**
 * What Refresh asks a task's idle session. The watcher only reads the session, which can't show what
 * changed outside it (a draft you sent, CI finishing), so the agent checks the world for itself.
 */
function refreshPrompt(task: Task): string {
  if (task.review) return `${resumeReviewPrompt(task)}\n${WAIT_ASK} ${FINISH_ASK}`;
  return (
    `I pressed Refresh on ${taskRef(task.id)} in Relay: its card may be out of date. Things may have changed outside this session since you last reported: ` +
    `I may have sent a Slack message you drafted or done something else you asked of me, and CI, reviewers, or other teams may have moved. ` +
    `Check where the task stands now by looking things up, not from memory, then bring the card up to date as the relay skill's Tasks section says: ` +
    `\`relay task update --status "<where it stands>"\`, with \`--blocked-on me\`, \`--blocked-on others\` (people you can bump), or \`--blocked-on hold\` (unmovable: freeze, date, other tasks, CI, bake) while it still waits, or \`relay task done --summary -\` if it's finished. ` +
    `If that frees you to carry on with work I already gave you the go-ahead for, carry on; otherwise just report. ${SUMMARY_STYLE}`
  );
}

function bumpPrompt(task: Task): string {
  const waiting = task.blockedReason ? ` (${task.blockedReason})` : "";
  return (
    `I pressed Bump on ${taskRef(task.id)} in Relay: it has been waiting on others for over 24 hours${waiting}. ` +
    `First check whether the people or pull requests it waits on have responded or moved (check Slack, GitHub, or wherever we're waiting). ` +
    `If they responded and that unblocks you to carry on with work I already gave you the go-ahead for, carry on and update the card. ` +
    `If we are still waiting on them, draft a short, polite bump in the right Slack thread or channel using the Slack draft tool (never send or schedule a message — only draft it for me to send), ` +
    `record any PR bump with \`relay board approval <pr-url> --bumped ...\` if it's for a PR, ` +
    `and reset the task's wait timer with \`relay task update --blocked-on others --bumped --reason "<what it still waits on>"\`.`
  );
}

const TRACK_PROMPT =
  "I pressed Track in Relay for this session. If it's working on a task (anything we'd keep going at until it's done), register it: " +
  '`relay task new "<short title>" --stage <stage> --status "<where it stands>"`, adding `--skip-plan` when I already gave you the go-ahead or there\'s nothing to plan. ' +
  "From then on, report as the relay skill's Tasks section says. If this session isn't working on a task, just tell me so.";

interface SessionPlace {
  sessionFile: string;
  name: string;
  live: { paneId: string; windowId: string; sessionName?: string; status: SessionStatus } | null;
}

/** omp starts session titles with a nerd-font icon, which messages can't show. */
function sessionName(title: string): string {
  return title.replace(/[\uE000-\uF8FF]|[\u{F0000}-\u{10FFFF}]/gu, "").trim() || "the session";
}

function describe(sessionFile: string, live: Map<string, Pane>): SessionPlace {
  const pane = live.get(sessionFile);
  const paneState = pane ? parsePaneTitle(pane.title, pane.cwd) : null;
  return {
    sessionFile,
    name: sessionName(paneState?.title || readSessionHeader(sessionFile).title),
    live: pane && paneState ? { paneId: pane.paneId, windowId: pane.windowId, sessionName: pane.sessionName, status: paneState.status } : null,
  };
}

/**
 * Every session a task has that's still around: open in relay, or saved to resume. A session that
 * moved on to another task stays among them, marked off the task.
 */
function sessionsOfTask(taskId: number, live: Map<string, Pane>): TaskSessionLink[] {
  const db = openBoardStore();
  let links: TaskSession[];
  try {
    links = taskSessions(db);
  } finally {
    db.close();
  }
  return (sessionsByTask(links, readSessionInfo(links.map((link) => link.sessionFile), live)).get(taskId) ?? []).filter((session) => session.live || existsSync(session.sessionFile));
}

/**
 * The session a task's controls act on: the one its card shows. `onTaskOnly` leaves out sessions
 * that moved on to another task, for what only the task's own session should hear.
 */
function taskSession(taskId: number, live: Map<string, Pane>, onTaskOnly: boolean): SessionPlace | null {
  const primary = primarySession(sessionsOfTask(taskId, live).filter((session) => session.onTask || !onTaskOnly));
  if (!primary) return null;
  const session = primary.live ? { ...primary.live, sessionName: live.get(primary.sessionFile)?.sessionName } : null;
  return { sessionFile: primary.sessionFile, name: sessionName(primary.title), live: session };
}

/**
 * Moves a task to Shipped and closes the relay tabs of its sessions, so finished work doesn't leave
 * windows behind. omp keeps their conversations to resume. A session still working, or one that
 * moved on to another task, stays open.
 */
async function completeTask(id: number): Promise<string> {
  const db = openBoardStore();
  try {
    reportTask(db, id, { stage: "done", blocked: null, at: new Date().toISOString() });
  } finally {
    db.close();
  }
  const open = sessionsOfTask(id, await liveSessions()).filter((session) => session.onTask && session.live);
  const idle = open.filter((session) => session.live!.status === "idle");
  for (const session of idle) await killWindow(session.live!.windowId);
  const closed = idle.length ? `; closed ${idle.length === 1 ? "its session" : `${idle.length} sessions`}` : "";
  const working = open.length - idle.length;
  const kept = working ? `; left ${working === 1 ? "a working session" : `${working} working sessions`} open` : "";
  return `Shipped ${taskRef(id)}${closed}${kept}`;
}

/**
 * Starts a session on a task in a new background relay tab: omp in the task's folder, on the
 * task's model and thinking level when it names them, linked to the task as soon as it knows its
 * session file, then handed the task.
 */
async function startTask(task: Task): Promise<string> {
  const cwd = task.cwd && existsSync(task.cwd) ? task.cwd : homedir();
  const { paneId, sessionFile } = await openAgentTab(cwd, modelArgs(task.model, task.thinkingLevel));
  const at = new Date().toISOString();
  const db = openBoardStore();
  try {
    db.transaction(() => {
      // Deleted while its session started: the new tab stays, but has nothing to work on.
      if (!getTask(db, task.id)) throw new ActionError(410, `${taskRef(task.id)} was deleted while its session started`);
      if (sessionFile) linkSession(db, task.id, sessionFile, at);
      markStarted(db, task.id, at);
    })();
  } finally {
    db.close();
  }
  // Without its session file, the board can't follow it: the session links itself.
  const prompt = sessionFile ? startPrompt(task) : `${startPrompt(task)}\n\nFirst, run \`relay task link ${task.id}\` so the board follows this session.`;
  await pasteText(paneId, prompt);
  return `Started ${taskRef(task.id)} in a new relay tab`;
}

function isTaskAction(action: string): action is TaskAction {
  return (TASK_ACTIONS as readonly string[]).includes(action);
}

function isSessionAction(action: string): action is SessionAction {
  return (SESSION_ACTIONS as readonly string[]).includes(action);
}

/** The body of a task control: `{ "task": 12 }`, or `{ "session": "<file>" }` for an untracked session's. */
export interface TaskActionTarget {
  task?: number;
  prerequisite?: number;
  session?: string;
  /** For approve-plan: the plan's revision, as the card you approved from showed it. */
  plan?: string;
  /** For rename: the task's new title. */
  title?: string;
  /** Set false when the caller shows the session in its own embedded terminal instead of raising an external terminal app. */
  focusTerminal?: boolean;
}

/**
 * Runs one of a task card's controls, or an untracked session's. `start` opens a session on the
 * task, `approve-plan` tells its session to carry out its plan, `open` shows its session in your
 * terminal; `ship` and `done` finish it, closing its idle sessions, and `send-back` returns a task
 * its agent called finished and shows you its session. `block` sets a task aside in the Blocked column until
 * `unblock` puts it back in its stage, or `resume` does and shows its session (or starts one).
 * `track` asks an untracked session to register its task, `close-session` closes its relay tab.
 */
export async function runTaskAction(action: string, target: TaskActionTarget): Promise<BoardActionResult> {
  const result = await executeTaskAction(action, target);
  if (result.status < 300 && action !== "open" && action !== "open-session") {
    notifyBoardChanged({ wakeWorkstreams: !isSessionAction(action) });
  }
  return result;
}

async function executeTaskAction(action: string, target: TaskActionTarget): Promise<BoardActionResult> {
  try {
    if (isSessionAction(action)) return await runSessionAction(action, target.session, target.focusTerminal);
    if (!isTaskAction(action)) return { status: 404, message: `no such action: ${action}` };
    if (typeof target.task !== "number") return { status: 400, message: "missing task" };
    const id = target.task;
    const db = openBoardStore();
    let task: Task | null;
    try {
      task = getTask(db, id);
      if (!task) return { status: 404, message: `no task ${taskRef(id)}` };
      const at = new Date().toISOString();
      switch (action) {
        case "add-dependency":
        case "remove-dependency": {
          const other = target.prerequisite;
          if (other === undefined || !Number.isSafeInteger(other) || other <= 0) return { status: 400, message: "which prerequisite task?" };
          const adding = action === "add-dependency";
          try {
            changeDependency(db, id, other, adding ? "add" : "remove");
          } catch (error) {
            return { status: 400, message: error instanceof Error ? error.message : String(error) };
          }
          return { status: 200, message: `${taskRef(id)} ${adding ? "depends on" : "no longer depends on"} ${taskRef(other)}` };
        }
        case "rename": {
          const next = target.title?.replace(/\s+/g, " ").trim();
          if (!next) return { status: 400, message: "missing title" };
          renameTask(db, id, next, at, { lock: true });
          return { status: 200, message: `Renamed ${taskRef(id)} to "${next}"` };
        }
        case "ship":
          if (!task.finishedAt) return { status: 409, message: `${taskRef(id)} isn't ready to ship` };
          break;
        case "send-back":
          if (!task.finishedAt) return { status: 409, message: `${taskRef(id)} isn't ready to ship` };
          sendBack(db, id, at);
          break;
        case "block":
          if (task.stage === "done") return { status: 409, message: `${taskRef(id)} is already shipped` };
          pauseTask(db, id, at);
          return { status: 200, message: `Blocked ${taskRef(id)}` };
        case "unblock":
          resumeTask(db, id, at);
          return { status: 200, message: `Unblocked ${taskRef(id)}` };
        case "refresh":
          if (!followsSession(task)) return { status: 409, message: `${taskRef(id)} has nothing for its session to refresh` };
          break;
        case "bump":
          if (!followsSession(task)) return { status: 409, message: `${taskRef(id)} isn't waiting on others right now` };
          break;
        case "mark-bumped":
          bumpTask(db, id, at);
          return { status: 200, message: `Marked ${taskRef(id)} as bumped — wait timer reset` };
        case "resume":
          resumeTask(db, id, at);
          break;
        case "reopen":
          reportTask(db, id, { stage: "doing", blocked: null, at });
          return { status: 200, message: `Reopened ${taskRef(id)}` };
        case "delete":
          deleteTask(db, id);
          return { status: 200, message: `Deleted ${taskRef(id)}` };
      }
    } finally {
      db.close();
    }

    if (action === "start") return { status: 200, message: await startTask(task) };
    if (action === "resume") {
      const session = taskSession(id, await liveSessions(), false);
      return session
        ? await showSession(session.sessionFile, session.live, session.name, { focusTerminal: target.focusTerminal })
        : { status: 200, message: await startTask(task) };
    }
    if (action === "ship" || action === "done") return { status: 200, message: await completeTask(id) };
    const session = taskSession(id, await liveSessions(), action === "approve-plan" || action === "refresh" || action === "bump");
    if (!session) {
      if (action === "send-back") return { status: 200, message: `Sent ${taskRef(id)} back; it has no session to open` };
      return { status: 409, message: action === "approve-plan" ? `${taskRef(id)} has no session to carry out its plan` : `${taskRef(id)} has no session yet` };
    }
    if (action === "open" || action === "send-back") {
      return await showSession(session.sessionFile, session.live, session.name, { focusTerminal: target.focusTerminal });
    }
    if (action === "refresh") return { status: 200, message: await refreshTask(task, session) };
    if (action === "bump") {
      const reopened = await promptSession(session.sessionFile, session.live, session.name, bumpPrompt(task));
      return { status: 200, message: `Asked "${session.name}" to check and draft a bump for ${taskRef(id)}${reopened ? " (reopened it in a new relay tab)" : ""}` };
    }
    // approve-plan: only the plan you read. One revised since waits for you to read it.
    if (!task.plan || task.planApprovedAt) return { status: 409, message: `${taskRef(id)} has no plan waiting for approval` };
    const revision = target.plan;
    if (revision === undefined || revision !== task.planAt) return { status: 409, message: `${taskRef(id)}'s plan changed since you looked; read the new one first` };
    if (task.review) {
      // The verdict command reads the decision in its own transaction. Never paste into a live review.
      const store = openBoardStore();
      let approved: Task | null;
      try {
        approved = store.transaction(() => {
          const current = getTask(store, id);
          if (session.live?.status === "asking" || (current?.review?.target?.verdict && session.live?.status === "working")) {
            throw new ActionError(409, "The session is finishing its review. Try again when it's idle.");
          }
          return approvePlan(store, id, revision, new Date().toISOString()) ? current : null;
        }).immediate();
      } finally {
        store.close();
      }
      if (!approved) return { status: 409, message: "This intent is no longer awaiting approval. Refresh the card." };
      if (session.live?.status !== "working") {
        try {
          await promptSession(session.sessionFile, session.live, session.name, refreshPrompt(approved));
        } catch {
          return { status: 409, message: "Intent saved. Press Refresh on the task to resume the review." };
        }
      }
      return { status: 200, message: `Approved intent for ${taskRef(id)}` };
    }
    const reopened = await promptSession(session.sessionFile, session.live, session.name, approvePrompt(task));
    const store = openBoardStore();
    try {
      approvePlan(store, id, revision, new Date().toISOString());
    } finally {
      store.close();
    }
    return { status: 200, message: `Approved the plan for ${taskRef(id)}${reopened ? " (reopened its session in a new relay tab)" : ""}` };
  } catch (error) {
    if (error instanceof ActionError) return { status: error.status, message: error.message };
    throw error;
  }
}

/**
 * Brings a task's card up to date. A working session can't take a prompt, so the watcher reads it
 * right away; an idle or closed one is asked to check where the task stands and report.
 */
async function refreshTask(task: Task, session: SessionPlace): Promise<string> {
  if (session.live?.status === "working") return `"${session.name}" is working, so relay read its session: ${await refreshWorkingSession(session.sessionFile)}`;
  const reopened = await promptSession(session.sessionFile, session.live, session.name, refreshPrompt(task));
  return `Asked "${session.name}" to check where ${taskRef(task.id)} stands${reopened ? " (reopened it in a new relay tab)" : ""}`;
}

async function runSessionAction(action: SessionAction, sessionFile: string | undefined, focusTerminal?: boolean): Promise<BoardActionResult> {
  if (typeof sessionFile !== "string") return { status: 400, message: "missing session" };
  const live = await liveSessions();
  // Only sessions open in relay are offered, so only those are taken.
  if (!live.has(sessionFile)) return { status: 410, message: "that session isn't open in relay anymore" };
  const session = describe(sessionFile, live);
  switch (action) {
    case "open-session":
      return await showSession(sessionFile, session.live, session.name, { focusTerminal });
    case "track":
      await promptSession(sessionFile, session.live, session.name, TRACK_PROMPT);
      return { status: 200, message: `Asked "${session.name}" to register its task` };
    case "dismiss": {
      const db = openBoardStore();
      try {
        dismissSession(db, sessionFile, new Date().toISOString());
      } finally {
        db.close();
      }
      return { status: 200, message: `"${session.name}" won't be offered for tracking again` };
    }
    case "close-session":
      // Like closing it from the phone: its tab goes, and omp keeps the conversation to resume.
      await killWindow(live.get(sessionFile)!.windowId);
      return { status: 200, message: `Closed "${session.name}"` };
  }
}

/** A task as the board's New Task sheet sends it: what you want done, which relay names it from. */
export interface NewTaskRequest {
  reviewLink?: string;
  details: string;
  /** Screenshots pasted into its details, saved for its agent to read. */
  images: UploadedImage[];
  approvePlan: boolean;
  /** Start a session on it now, rather than keeping it as an idea. */
  start: boolean;
  /** A `provider/id` from `omp models`; omitted for omp's default. */
  model?: string;
  /** omp's thinking level for its sessions; omitted for the default. */
  thinkingLevel?: string;
}

/** Where sessions on tasks made from the board start: a scratch folder, since agents pick their repos themselves. */
const NEW_TASK_FOLDER = "/tmp";

/** Creates a task from the board, naming it in the background and starting a session on it when asked. */
export async function createTaskFromBoard(request: NewTaskRequest): Promise<BoardActionResult & { task?: number }> {
  const written = request.reviewLink ? `Review ${request.reviewLink}` : request.details.trim();
  if (!written) return { status: 400, message: "say what you want done" };
  if (request.model && !(await listModels()).some((option) => option.selector === request.model)) {
    return { status: 400, message: `omp has no model ${request.model}` };
  }
  // Its screenshots go below what you wrote, one "[Attached image: <path>]" line each, like the phone's.
  const attachments = (await saveUploadedImages(request.images)).join("\n");
  const details = [request.details.trim(), attachments].filter(Boolean).join("\n\n");
  const title = provisionalTitle(written);
  const at = new Date().toISOString();
  const db = openBoardStore();
  let task: Task;
  try {
    task = createTask(db, {
      title,
      details,
      stage: "idea",
      status: null,
      approvePlan: request.approvePlan,
      reviewLink: request.reviewLink,
      cwd: NEW_TASK_FOLDER,
      model: request.model ?? null,
      thinkingLevel: request.thinkingLevel ?? null,
      at,
    });
  } finally {
    db.close();
  }
  notifyBoardChanged({ wakeWorkstreams: true });
  void nameTask(task.id, request.reviewLink ? `${written}\n${request.details}` : written, title);
  if (!request.start) return { status: 200, message: `Saved ${taskRef(task.id)} in Ideas`, task: task.id };
  try {
    const message = await startTask(task);
    notifyBoardChanged();
    return { status: 200, message, task: task.id };
  } catch (error) {
    // The task stays as an idea, so Start can try again.
    const why = error instanceof Error ? error.message : String(error);
    return { status: error instanceof ActionError ? error.status : 500, message: `Saved ${taskRef(task.id)}, but couldn't start it: ${why}`, task: task.id };
  }
}

/** Resolve the same session as Open, never a past session that now belongs to another task. */
async function modelSession(id: number) {
  const live = await liveSessions();
  const primary = primarySession(sessionsOfTask(id, live));
  if (!primary?.onTask) throw new ActionError(409, "No current session on this task.");
  const pane = live.get(primary.sessionFile);
  return { file: primary.sessionFile, pane, status: pane ? parsePaneTitle(pane.title, pane.cwd).status : "closed" };
}

/** Read full model and effort state on demand when the picker opens. */
export async function taskModel(id: number) {
  const { file, status } = await modelSession(id);
  const { model, thinkingLevel } = await scanSessionFile(file);
  if (!model) throw new ActionError(409, "Waiting for omp to record the model. Try again after the first message.");
  return { session: file, status, model, thinkingLevel };
}

export async function switchTaskModel(id: number, body: Record<string, unknown>): Promise<void> {
  const option = (await listModels()).find((row) => row.selector === body.model);
  if (!option) throw new ActionError(400, "Choose a model available in omp.");
  const level = body.thinkingLevel ?? null;
  if (level !== null && (typeof level !== "string" || !option.thinkingLevels.includes(level))) {
    throw new ActionError(400, "That model doesn't support this thinking level.");
  }
  const { file, pane } = await modelSession(id);
  if (body.session !== file || typeof body.fromModel !== "string") throw new ActionError(409, "The task's session changed. Reopen details.");
  const db = openBoardStore();
  try {
    const checkTask = () => {
      const task = getTask(db, id);
      if (!task || task.stage === "done" || currentTask(db, file) !== id) throw new ActionError(409, "This session is no longer on an open task.");
    };
    checkTask();
    const choice = { model: option.selector, thinkingLevel: level };
    await changeSessionModel(file, pane?.paneId, body.fromModel, choice, checkTask);
    checkTask();
    updateTask(db, id, { ...choice, at: new Date().toISOString() });
  } finally {
    db.close();
  }
  notifyBoardChanged();
}

/** Fields to update on an existing task from the board (idea ticket editor or inline model picker). */
export interface TaskEditRequest {
  task: number;
  title?: string;
  details?: string | null;
  /** Additional screenshots pasted while editing, appended to details. */
  images: UploadedImage[];
  approvePlan?: boolean;
  /** `undefined` leaves it unchanged; `null` resets to omp's default. */
  model?: string | null;
  /** `undefined` leaves it unchanged; `null` resets to omp's default. */
  thinkingLevel?: string | null;
  /** Save and immediately start a session on the updated task. */
  start: boolean;
}

/** Updates a task's title, context, plan-approval setting, or launch model, and optionally starts it. */
export async function editTaskFromBoard(request: TaskEditRequest): Promise<BoardActionResult> {
  let selectedOption: ModelOption | undefined;
  if (typeof request.model === "string") {
    selectedOption = (await listModels()).find((option) => option.selector === request.model);
    if (!selectedOption) return { status: 400, message: `omp has no model ${request.model}` };
  }

  const db = openBoardStore();
  let existing: Task | null;
  try {
    existing = getTask(db, request.task);
  } finally {
    db.close();
  }
  if (!existing) return { status: 404, message: `no task ${taskRef(request.task)}` };
  if (request.start && existing.stage === "done") {
    return { status: 409, message: `${taskRef(request.task)} is already shipped` };
  }

  const attachments = request.images.length > 0 ? (await saveUploadedImages(request.images)).join("\n") : "";
  let details = request.details;
  if (attachments) {
    const base = (details !== undefined ? details : existing.details)?.trim() ?? "";
    details = [base, attachments].filter(Boolean).join("\n\n");
  }

  let thinkingLevel = request.thinkingLevel;
  if (selectedOption && thinkingLevel === undefined && existing.thinkingLevel && !selectedOption.thinkingLevels.includes(existing.thinkingLevel)) {
    thinkingLevel = null;
  }

  const at = new Date().toISOString();
  const writeDb = openBoardStore();
  let updated: Task;
  try {
    updated = updateTask(writeDb, request.task, {
      title: request.title,
      details,
      approvePlan: request.approvePlan,
      model: request.model,
      thinkingLevel,
      at,
    });
  } finally {
    writeDb.close();
  }

  notifyBoardChanged({ wakeWorkstreams: true });

  if (!request.start) {
    const onlyModel =
      request.title === undefined &&
      details === undefined &&
      request.approvePlan === undefined &&
      (request.model !== undefined || thinkingLevel !== undefined);
    return { status: 200, message: onlyModel ? `Updated model for ${taskRef(updated.id)}` : `Saved ${taskRef(updated.id)}` };
  }

  try {
    const message = await startTask(updated);
    notifyBoardChanged();
    return { status: 200, message };
  } catch (error) {
    const why = error instanceof Error ? error.message : String(error);
    return { status: error instanceof ActionError ? error.status : 500, message: `Saved ${taskRef(updated.id)}, but couldn't start it: ${why}` };
  }
}

/** Reads a small JSON body, refusing anything past `maxBytes`. */
export async function readJsonBody(req: IncomingMessage, maxBytes = MAX_TASK_BODY_BYTES): Promise<Record<string, unknown>> {
  let raw = "";
  for await (const chunk of req) {
    raw += chunk;
    if (raw.length > maxBytes) throw new Error("request body too large");
  }
  const body = JSON.parse(raw || "{}") as unknown;
  if (typeof body !== "object" || body === null || Array.isArray(body)) throw new Error("expected a JSON object");
  return body as Record<string, unknown>;
}

/** Checks a New Task body's fields. */
export function parseNewTask(body: Record<string, unknown>): NewTaskRequest {
  const text = (key: string): string | undefined => {
    const value = body[key];
    if (value === undefined || value === null) return undefined;
    if (typeof value !== "string") throw new Error(`${key} must be text`);
    return value;
  };
  const details = text("details")?.trim() ?? "";
  const reviewLink = text("reviewLink")?.trim();
  if (reviewLink !== undefined && !isReviewLink(reviewLink)) throw new Error("Paste a GitHub pull request or Slack message link");
  if (!details && !reviewLink) throw new Error("missing details");
  const thinkingLevel = text("thinkingLevel") || undefined;
  if (thinkingLevel && THINKING_LEVELS[thinkingLevel] !== true) throw new Error(`unknown thinking level: ${thinkingLevel}`);
  return {
    details,
    images: parseUploadedImages(body.images),
    reviewLink,
    approvePlan: !!reviewLink || body.approvePlan === true,
    start: body.start === true,
    model: text("model") || undefined,
    thinkingLevel,
  };
}

/** Checks an Edit Task body's fields, preserving the distinction between omitted keys and explicit `null` resets. */
export function parseTaskEdit(body: Record<string, unknown>): TaskEditRequest {
  const task = body.task;
  if (typeof task !== "number" || !Number.isSafeInteger(task) || task <= 0) throw new Error("missing task");

  let title: string | undefined;
  if ("title" in body && body.title !== undefined) {
    if (typeof body.title !== "string") throw new Error("title must be text");
    const normalized = body.title.replace(/\s+/g, " ").trim();
    if (!normalized) throw new Error("title cannot be empty");
    title = normalized;
  }

  let details: string | null | undefined;
  if ("details" in body && body.details !== undefined) {
    if (body.details === null) {
      details = null;
    } else if (typeof body.details === "string") {
      const trimmed = body.details.trim();
      details = trimmed ? trimmed : null;
    } else {
      throw new Error("details must be text");
    }
  }

  let approvePlan: boolean | undefined;
  if ("approvePlan" in body && body.approvePlan !== undefined) {
    if (typeof body.approvePlan !== "boolean") throw new Error("approvePlan must be true or false");
    approvePlan = body.approvePlan;
  }

  let model: string | null | undefined;
  if ("model" in body && body.model !== undefined) {
    if (body.model === null) {
      model = null;
    } else if (typeof body.model === "string") {
      const trimmed = body.model.trim();
      model = trimmed ? trimmed : null;
    } else {
      throw new Error("model must be text");
    }
  }

  let thinkingLevel: string | null | undefined;
  if ("thinkingLevel" in body && body.thinkingLevel !== undefined) {
    if (body.thinkingLevel === null) {
      thinkingLevel = null;
    } else if (typeof body.thinkingLevel === "string") {
      const trimmed = body.thinkingLevel.trim();
      if (!trimmed) {
        thinkingLevel = null;
      } else {
        if (THINKING_LEVELS[trimmed] !== true) throw new Error(`unknown thinking level: ${trimmed}`);
        thinkingLevel = trimmed;
      }
    } else {
      throw new Error("thinkingLevel must be text");
    }
  }

  if ("start" in body && body.start !== undefined && typeof body.start !== "boolean") {
    throw new Error("start must be true or false");
  }

  return {
    task,
    title,
    details,
    images: parseUploadedImages(body.images),
    approvePlan,
    model,
    thinkingLevel,
    start: body.start === true,
  };
}
