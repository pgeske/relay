import { readConversationText, type ConversationTurn } from "./server/messages.ts";
import { resolveSessionFile } from "./server/sessionFile.ts";
import { captureStyledRow, listOmpPanes } from "./tmux.ts";

/** tmux capture-pane -e emits separate underline, colour and reset sequences. Count cells,
 * not code points: a wide icon before the link takes two terminal columns. */
export function underlinedLabel(line: string, column: number): string | null {
  for (const match of line.matchAll(/\x1b\[4m(.*?)(?:\x1b\[(?:0|24)?m|$)/g)) {
    const start = Bun.stringWidth(line.slice(0, match.index));
    if (column < start) return null;
    const label = Bun.stripANSI(match[1]);
    if (column < start + Bun.stringWidth(label)) return label;
  }
  return null;
}

/** A reused label like “here” must not silently open some other message's destination. */
export function uniqueLink(label: string, turns: ConversationTurn[]): string | null {
  const destinations = new Set<string>();
  for (const { text } of turns) {
    if (!text.includes("[")) continue;
    Bun.markdown.render(text, {
      link(children, { href }) {
        if (children === label) destinations.add(href);
        return children;
      },
    });
    if (destinations.size > 1) return null;
  }
  const [url] = destinations;
  return url && /^https?:\/\//i.test(url) && URL.canParse(url) ? url : null;
}

/** Internal helper for the macOS terminal. Echo the row so the app can reject a stale click. */
export async function resolveTerminalLink([paneId, y, x]: string[]) {
  if (!/^%\d+$/.test(paneId) || !/^-?\d+$/.test(y) || !/^\d+$/.test(x)) return null;
  const pane = (await listOmpPanes()).find((candidate) => candidate.paneId === paneId);
  if (!pane) return null;
  const styled = await captureStyledRow(paneId, Number(y));
  const label = underlinedLabel(styled, Number(x));
  if (!label) return null;
  const file = await resolveSessionFile(pane);
  if (!file) return null;
  const url = uniqueLink(label, await readConversationText(file));
  return url ? { line: Bun.stripANSI(styled), url } : null;
}
