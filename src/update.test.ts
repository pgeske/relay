import { expect, test } from "bun:test";
import { expectedChecksum, isNewerVersion, updateNoticeText } from "./update.ts";

test("compares versions numerically, not as text", () => {
  expect(isNewerVersion("0.10.0", "0.9.3")).toBe(true);
  expect(isNewerVersion("0.9.3", "0.10.0")).toBe(false);
  expect(isNewerVersion("1.0.0", "0.99.99")).toBe(true);
});

test("an equal version is not an update, with or without a v prefix", () => {
  expect(isNewerVersion("v0.2.0", "0.2.0")).toBe(false);
  expect(isNewerVersion("0.2.1", "v0.2.0")).toBe(true);
});

test("a release's checksums name each asset, and a release without the macOS app has none for it", () => {
  const checksums = "aaa  relay-darwin-arm64\nbbb  relay-macos.zip\n";
  expect(expectedChecksum(checksums, "relay-darwin-arm64")).toBe("aaa");
  expect(expectedChecksum(checksums, "relay-macos.zip")).toBe("bbb");
  expect(expectedChecksum("aaa  relay-darwin-arm64\n", "relay-macos.zip")).toBeUndefined();
});

test("update notice surfaces newer releases and matching-version app migrations, without downgrading dev builds", () => {
  expect(updateNoticeText("0.2.51", "0.2.50", false)).toBe("relay 0.2.51 available: run relay update");
  expect(updateNoticeText("0.2.51", "0.2.51", true)).toBe("Relay app rename pending: run relay update");
  expect(updateNoticeText("0.2.51", "0.2.51", false)).toBeNull();
  expect(updateNoticeText("0.2.51", "0.2.52", true)).toBeNull();
});
