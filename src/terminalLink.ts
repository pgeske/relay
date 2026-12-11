import { readConversationText, type ConversationTurn } from "./server/messages.ts";
import { resolveSessionFile } from "./server/sessionFile.ts";
import { captureStyledRow, listOmpPanes } from "./tmux.ts";

/** tmux can combine underline with bold or italic. Ignore colour sequences: an RGB
 * component of 4 is not an underline. Count terminal cells to account for wide icons. */
export function underlinedLabel(line: string, column: number): string | null {
  let from: number | undefined;
  for (const match of line.matchAll(/\x1b\[([\d;:]*)m/g)) {
    if (/^(38|48|58)[;:]/.test(match[1])) continue;
    for (const code of match[1].split(";")) {
      if (code === "4") from ??= match.index + match[0].length;
      if (from === undefined || (code !== "" && code !== "0" && code !== "24")) continue;
      const label = labelAt(line, column, from, match.index);
      if (label) return label;
      from = undefined;
    }
  }
  return from === undefined ? null : labelAt(line, column, from, line.length);
}

function labelAt(line: string, column: number, from: number, to: number): string | null {
  const start = Bun.stringWidth(line.slice(0, from));
  const label = Bun.stripANSI(line.slice(from, to));
  return column >= start && column < start + Bun.stringWidth(label) ? label : null;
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
  // Unlike plain capture-pane, -e preserves padding on rows with a background colour.
  return url ? { line: Bun.stripANSI(styled).trimEnd(), url } : null;
}
