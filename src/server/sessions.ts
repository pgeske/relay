import { closeSync, fstatSync, openSync, readSync, statSync } from "node:fs";
import { stat } from "node:fs/promises";
import { basename } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { ensureSession, listOmpPanes, listTmuxSessions, type Pane } from "../tmux.ts";
import { resolveSessionFile, type ResolveOptions } from "./sessionFile.ts";
import { readModelState } from "./modelState.ts";
import { parseJsonEntry } from "./messages.ts";

/** "asking": omp is waiting on the user to answer a question or pick a choice (its title's `!`). */
export type SessionStatus = "working" | "idle" | "asking";

export type Session = {
  id: string;
  windowId: string;
  windowIndex: number;
  tmuxSession: string;
  title: string;
  status: SessionStatus;
  unread: boolean;
  focused: boolean;
  cwd: string;
  sessionFile: string | null;
  updatedAt: string;
  /** Active `provider/id`, or null when unknown. */
  model: string | null;
  thinkingLevel: string | null;
};

/**
 * omp's pane title is `π > <title>` while idle, `π ! <title>` while it waits on the user to
 * answer a question, and `π <spinner> <title>` while working (braille, pulse, line, or `:` when
 * animated spinners are off; `π: <title>` with no space is omp's status-disabled format).
 * The nerd-font glyph that omp puts in front of the title is kept as-is.
 * Until omp names the session, the title is just the directory name; that comes back
 * empty so the app shows its placeholder instead of an internal path like "tmp".
 */
export function parsePaneTitle(raw: string, cwd: string): { title: string; status: SessionStatus } {
  const { title, status } = splitPaneTitle(raw);
  return { title: title === basename(cwd) ? "" : title, status };
}

/** Non-braille spinner frames omp emits while working (pulse, line, and static-working `:`). */
const WORKING_MARKERS: Record<string, true> = {
  "○": true, "◔": true, "◑": true, "◕": true, "●": true,
  "-": true, "\\": true, "|": true, "/": true, ":": true,
};

function isWorkingMarker(token: string): boolean {
  if (!token) return false;
  const code = token.codePointAt(0);
  if (code !== undefined && code >= 0x2800 && code <= 0x28ff && token.length === String.fromCodePoint(code).length) return true;
  return WORKING_MARKERS[token] === true;
}

function splitPaneTitle(raw: string): { title: string; status: SessionStatus } {
  const trimmed = raw.trim();
  if (!trimmed.startsWith("π")) return { title: trimmed, status: "idle" };
  // `π: <title>` (no space before `:`) is omp's status-disabled title, not a working marker.
  if (trimmed.startsWith("π:")) return { status: "idle", title: trimmed.slice(2).trim() };
  const rest = trimmed.slice(1).trimStart();
  if (!rest) return { status: "idle", title: "" };
  const space = rest.indexOf(" ");
  const token = space === -1 ? rest : rest.slice(0, space);
  const after = space === -1 ? "" : rest.slice(space + 1).trim();
  if (token === ">") return { status: "idle", title: after };
  if (token === "!") return { status: "asking", title: after };
  if (isWorkingMarker(token)) return { status: "working", title: after };
  // Anything without an explicit working marker is idle; never guess working.
  return { status: "idle", title: rest };
}

/**
 * A relay tab's title and status, with the status checked against its session log. omp keeps its
 * working spinner after the agent's turn ends while a background job it started still runs
 * ("Waiting for background job"), though the agent has said its piece and waits on you; that counts as idle.
 */
export function readPaneState(pane: Pane, sessionFile: string): { title: string; status: SessionStatus } {
  const state = parsePaneTitle(pane.title, pane.cwd);
  return state.status === "working" && turnFinished(sessionFile) ? { ...state, status: "idle" } : state;
}

/** How far back `turnFinished` reads, in chunks of `TAIL_CHUNK_BYTES`; a longer final answer counts as unfinished. */
const TAIL_MAX_BYTES = 4 * 1024 * 1024;
const TAIL_CHUNK_BYTES = 64 * 1024;

/**
 * Whether the agent's turn is over: the newest message in its log is an answer it finished (or you
 * stopped), not a tool call, a tool's result, or a message it hasn't answered yet. Bookkeeping
 * omp writes after a turn (usage, titles) doesn't count.
 */
export function turnFinished(sessionFile: string): boolean {
  const entry = lastSessionValue(sessionFile, (entry) => entry.type === "message" || entry.type === "custom_message" ? entry : null);
  const message = entry?.type === "message" ? (entry.message as { role?: unknown; stopReason?: unknown } | undefined) : undefined;
  return message?.role === "assistant" && (message.stopReason === "stop" || message.stopReason === "aborted");
}

const modelCache = new Map<string, { stamp: string; model: string | null }>();

/** Board rows need the latest model, not a full scan of every session's history. */
export function recentSessionModel(file: string): string | null {
  let info;
  try {
    info = statSync(file);
  } catch {
    return null;
  }
  const stamp = `${info.ino}:${info.size}:${info.mtimeMs}`;
  const cached = modelCache.get(file);
  if (cached?.stamp === stamp) return cached.model;
  const model = lastSessionValue(file, (entry) => {
    if (entry.type === "model_change" && typeof entry.model === "string") return entry.model;
    const message = entry.message as { role?: string; provider?: string; model?: string } | undefined;
    if (entry.type === "message" && message?.role === "assistant" && message.provider && message.model) {
      return `${message.provider}/${message.model}`;
    }
    return null;
  });
  modelCache.set(file, { stamp, model });
  return model;
}

/** Read the tail backwards and stop on the first matching entry. */
function lastSessionValue<T>(sessionFile: string, select: (entry: Record<string, unknown>) => T | null): T | null {
  let fd: number;
  try {
    fd = openSync(sessionFile, "r");
  } catch {
    return null;
  }
  try {
    const size = fstatSync(fd).size;
    // The start of the line cut off at the right end of the chunk last read.
    let carry = Buffer.alloc(0);
    for (let position = size; position > 0 && size - position < TAIL_MAX_BYTES; ) {
      const start = Math.max(0, position - TAIL_CHUNK_BYTES);
      const chunk = Buffer.allocUnsafe(position - start);
      readSync(fd, chunk, 0, chunk.length, start);
      const text = Buffer.concat([chunk, carry]);
      // Only the file's first line starts at a chunk's start; elsewhere the text before the first newline is a line's tail.
      const firstNewline = start === 0 ? -1 : text.indexOf(0x0a);
      position = start;
      if (start > 0 && firstNewline === -1) {
        carry = text;
        continue;
      }
      carry = text.subarray(0, firstNewline + 1);
      const lines = text.subarray(firstNewline + 1).toString("utf8").split("\n");
      for (let index = lines.length - 1; index >= 0; index -= 1) {
        const entry = parseJsonEntry(lines[index]!);
        const value = entry && select(entry);
        if (value !== null) return value;
      }
    }
    return null;
  } finally {
    closeSync(fd);
  }
}

export async function toSession(pane: Pane, options: ResolveOptions = {}): Promise<Session> {
  const sessionFile = await resolveSessionFile(pane, options);
  const { title, status } = parsePaneTitle(pane.title, pane.cwd);
  let updatedAt = new Date(0).toISOString();
  if (sessionFile) {
    try {
      updatedAt = (await stat(sessionFile)).mtime.toISOString();
    } catch {
      // File vanished between resolution and stat; keep the epoch placeholder.
    }
  }
  const { model, thinkingLevel } = await readModelState(sessionFile);
  return {
    id: pane.paneId,
    windowId: pane.windowId,
    windowIndex: pane.windowIndex,
    tmuxSession: pane.sessionName,
    title,
    status,
    unread: pane.bellFlag,
    focused: pane.windowActive && pane.sessionAttached,
    cwd: pane.cwd,
    sessionFile,
    updatedAt,
    model,
    thinkingLevel,
  };
}

/** Lists omp panes as sessions, creating a detached `omp` session if tmux has none at all. */
export async function listSessions(): Promise<Session[]> {
  let panes = await listOmpPanes();
  if (panes.length === 0 && (await listTmuxSessions()).length === 0) {
    await ensureSession();
    for (let attempt = 0; attempt < 6 && panes.length === 0; attempt += 1) {
      await sleep(250);
      panes = await listOmpPanes();
    }
  }
  const sessions = await Promise.all(panes.map((pane) => toSession(pane)));
  return sessions.sort((a, b) => a.windowIndex - b.windowIndex || a.tmuxSession.localeCompare(b.tmuxSession));
}

export async function findSessionPane(paneId: string): Promise<Pane | undefined> {
  return (await listOmpPanes()).find((pane) => pane.paneId === paneId);
}
