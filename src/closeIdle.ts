import { homedir } from "node:os";
import { parsePaneTitle } from "./server/sessions.ts";
import { AGENT_COMMAND, displayMessage, killWindow, listPanes, newWindow, type Pane } from "./tmux.ts";

export type IdleCleanupPlan = {
  /** Window IDs whose panes are all idle omp sessions. */
  closeWindowIds: string[];
  /** Sessions where every window will close, so open a fresh tab first to keep the session alive. */
  freshTabs: Array<{ sessionName: string; cwd: string }>;
};

type WindowGroup = {
  windowId: string;
  active: boolean;
  panes: Pane[];
};

function isIdleWindow(window: WindowGroup): boolean {
  return (
    window.panes.length > 0 &&
    window.panes.every((pane) => pane.command === AGENT_COMMAND && parsePaneTitle(pane.title, pane.cwd).status === "idle")
  );
}

/** True when a window is already a single fresh, unnamed idle omp tab ("New session"). */
function isBlankNewSessionWindow(window: WindowGroup): boolean {
  if (window.panes.length !== 1) return false;
  const pane = window.panes[0];
  if (pane.command !== AGENT_COMMAND) return false;
  const parsed = parsePaneTitle(pane.title, pane.cwd);
  return parsed.status === "idle" && parsed.title === "";
}

/**
 * Decides which tabs to close so every idle agent tab is removed while active
 * (working or asking) and non-agent tabs stay open. When every tab in a session
 * is idle, plans a fresh tab first so tmux does not exit the session.
 */
export function planIdleCleanup(panes: Pane[]): IdleCleanupPlan {
  const sessions = new Map<string, Map<string, WindowGroup>>();
  for (const pane of panes) {
    let windows = sessions.get(pane.sessionName);
    if (!windows) {
      windows = new Map();
      sessions.set(pane.sessionName, windows);
    }
    let group = windows.get(pane.windowId);
    if (!group) {
      group = { windowId: pane.windowId, active: pane.windowActive, panes: [] };
      windows.set(pane.windowId, group);
    } else if (pane.windowActive) {
      group.active = true;
    }
    group.panes.push(pane);
  }

  const closeWindowIds: string[] = [];
  const freshTabs: Array<{ sessionName: string; cwd: string }> = [];

  for (const [sessionName, windowMap] of sessions) {
    const windows = [...windowMap.values()];
    const idleWindows = windows.filter(isIdleWindow);
    if (idleWindows.length === 0) continue;

    if (idleWindows.length === windows.length) {
      // Already down to a single blank "New session" tab: avoid pointlessly respawning omp.
      if (windows.length === 1 && isBlankNewSessionWindow(windows[0])) continue;
      const anchor = windows.find((w) => w.active) ?? windows[0];
      const cwd = anchor.panes[0]?.cwd || homedir();
      freshTabs.push({ sessionName, cwd });
    }

    for (const window of idleWindows) closeWindowIds.push(window.windowId);
  }

  return { closeWindowIds, freshTabs };
}

export function formatCloseSummary(closed: number): string {
  if (closed === 0) return "No idle tabs to close";
  return closed === 1 ? "Closed 1 idle tab" : `Closed ${closed} idle tabs`;
}

export async function closeIdleTabs(options: { notify?: boolean } = {}): Promise<{ closed: number; message: string }> {
  const plan = planIdleCleanup(await listPanes());

  // Open any replacement tabs first so killing the old windows never empties a session.
  for (const { sessionName, cwd } of plan.freshTabs) {
    await newWindow(sessionName, cwd);
  }

  let closed = 0;
  for (const windowId of plan.closeWindowIds) {
    try {
      await killWindow(windowId);
      closed += 1;
    } catch (error) {
      // A tab may already have exited between listPanes() and killWindow().
      if (!/can't find window/.test(String(error))) throw error;
    }
  }

  const message = formatCloseSummary(closed);
  if (options.notify) await displayMessage(message);
  return { closed, message };
}
