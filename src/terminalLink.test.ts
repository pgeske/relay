import { expect, test } from "bun:test";
import { underlinedLabel, uniqueLink } from "./terminalLink.ts";

test("a wide prefix and colour escapes don't shift either edge of a stale link", () => {
  const line = " 界 \x1b[4m\x1b[38;2;140;170;238mRead more\x1b[0m or \x1b[4mvisit\x1b[24m";
  expect(underlinedLabel(line, 3)).toBeNull();
  expect(underlinedLabel(line, 4)).toBe("Read more");
  expect(underlinedLabel(line, 12)).toBe("Read more");
  expect(underlinedLabel(line, 13)).toBeNull();
  expect(underlinedLabel(line, 17)).toBe("visit");
  expect(underlinedLabel("Read more", 0)).toBeNull();
});

test("combined attributes start underlines but RGB components do not", () => {
  const row = "\x1b[38;2;4;0;4mplain \x1b[1;4mBold\x1b[0;3;4mItalic\x1b[0m  ";
  expect(underlinedLabel(row, 2)).toBeNull();
  expect(underlinedLabel(row, 6)).toBe("Bold");
  expect(underlinedLabel(row, 10)).toBe("Italic");
  expect(underlinedLabel(row, 16)).toBeNull();
});

test("resolve a complete Markdown label without treating code as a link", () => {
  const url = "https://example.org/reports/a(b)?one=1&two=2";
  const text = `See [Report — results](${url}). \`[Report — results](https://other.example)\``;
  expect(uniqueLink("Report — results", [{ role: "assistant", text }])).toBe(url);
  expect(uniqueLink("Report", [{ role: "assistant", text }])).toBeNull();
});

test("reject conflicting destinations and non-web links", () => {
  expect(uniqueLink("here", [
    { role: "user", text: "[here](https://example.org/1)" },
    { role: "assistant", text: "[here](https://example.org/2)" },
  ])).toBeNull();
  expect(uniqueLink("here", [{ role: "assistant", text: "[here](file:///tmp/example)" }])).toBeNull();
});
