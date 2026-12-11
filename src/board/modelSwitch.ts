import { setTimeout as sleep } from "node:timers/promises";
import { scanSessionFile } from "../server/modelState.ts";
import { resolveSessionFile } from "../server/sessionFile.ts";
import { findSessionPane, parsePaneTitle } from "../server/sessions.ts";
import { pasteText } from "../tmux.ts";
import { ActionError, releaseSession, reopen, tryReserveSession, waitUntilReady } from "./serve.ts";

const terminal = {
  async resume(file: string) {
    const { paneId } = await reopen(file, false);
    await waitUntilReady(paneId);
    return paneId;
  },
  async status(id: string, file: string) {
    const pane = await findSessionPane(id);
    if (!pane || !pane.title.trim().startsWith("π") || await resolveSessionFile(pane) !== file) {
      throw new ActionError(409, "The session closed or moved. Reopen task details and try again.");
    }
    return parsePaneTitle(pane.title, pane.cwd).status;
  },
  send: pasteText,
  now: Date.now,
  wait: () => sleep(400),
};

/** `/handoff` runs in the background. An idle pane or an older summary isn't proof it finished. */
export async function changeSessionModel(
  file: string,
  paneId: string | undefined,
  fromModel: string,
  choice: { model: string; thinkingLevel: string | null },
  checkTask: () => void,
  io = terminal,
): Promise<void> {
  if (!tryReserveSession(file, "switch")) throw new ActionError(409, "This session is already busy. Try again when it's idle.");
  try {
    const id = paneId ?? await io.resume(file);
    const idle = async () => {
      const status = await io.status(id, file);
      checkTask();
      if (status === "asking") throw new ActionError(409, "Answer the session's question first.");
      if (status !== "idle") throw new ActionError(409, "Wait for the session to finish before switching models.");
    };
    await idle();
    const before = await scanSessionFile(file);
    if (before.model !== fromModel) throw new ActionError(409, "The model changed. Reopen task details and try again.");
    const { model, thinkingLevel } = choice;
    if (model === fromModel) {
      if (!thinkingLevel || thinkingLevel === before.thinkingLevel) return;
      await io.send(id, `/effort ${thinkingLevel}`);
    } else {
      await io.send(id, "/handoff");
      const deadline = io.now() + 300_000;
      while (true) {
        await io.wait();
        const state = await scanSessionFile(file);
        if (state.model !== fromModel || state.turnId !== before.turnId) {
          throw new ActionError(409, "The conversation changed during handoff. Relay didn't switch models.");
        }
        if (io.now() >= deadline) throw new ActionError(504, "No handoff confirmed. Relay didn't switch models. Check the session for errors.");
        if (!state.handoffId || state.handoffId === before.handoffId) continue;
        await idle();
        break;
      }
      // omp accepts the effort suffix in the same session-only selection.
      await io.send(id, `/switch ${model}${thinkingLevel ? `:${thinkingLevel}` : ""}`);
    }

    const deadline = io.now() + 20_000;
    while (io.now() < deadline) {
      await io.wait();
      const state = await scanSessionFile(file);
      const confirmed = model === fromModel || (state.modelChangeId && state.modelChangeId !== before.modelChangeId);
      if (confirmed && state.model === model && (!thinkingLevel || state.thinkingLevel === thinkingLevel)) {
        await io.status(id, file);
        return;
      }
    }
    throw new ActionError(504, "Couldn't confirm the new settings. Check the session before trying again.");
  } finally {
    releaseSession(file);
  }
}
