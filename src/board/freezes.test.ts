import { describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createFreezeCache, frozenBranchReason, parseFrozenBranches } from "./freezes.ts";

describe("parseFrozenBranches", () => {
  test("normalizes keys to lowercase and defaults blank or boolean entries to Code freeze", () => {
    const map = parseFrozenBranches(
      JSON.stringify({
        "Acme/API:main": "Release freeze",
        "acme/web:prod": "   ",
        "acme/infra": true,
        "acme/ignored": false,
      }),
    );

    expect(map.get("acme/api:main")).toBe("Release freeze");
    expect(map.get("acme/web:prod")).toBe("Code freeze");
    expect(map.get("acme/infra")).toBe("Code freeze");
    expect(map.has("acme/ignored")).toBe(false);
  });

  test("rejects non-object JSON", () => {
    expect(() => parseFrozenBranches("[]")).toThrow();
    expect(() => parseFrozenBranches("not json")).toThrow();
  });
});

describe("frozenBranchReason", () => {
  const frozen = parseFrozenBranches(
    JSON.stringify({
      "acme/api:main": "Holiday freeze",
      "acme/infra": "Repo locked",
    }),
  );

  test("matches repo:branch case-insensitively", () => {
    expect(frozenBranchReason({ repo: "Acme/API", baseBranch: "MAIN" }, frozen)).toBe("Holiday freeze");
    expect(frozenBranchReason({ repo: "acme/api", baseBranch: "staging" }, frozen)).toBeNull();
  });

  test("falls back to repo-wide freeze when branch isn't listed", () => {
    expect(frozenBranchReason({ repo: "acme/infra", baseBranch: "release" }, frozen)).toBe("Repo locked");
    expect(frozenBranchReason({ repo: "acme/infra" }, frozen)).toBe("Repo locked");
  });
});

describe("createFreezeCache", () => {
  test("caches within TTL and refreshes after expiry", async () => {
    let clock = 1_000;
    let calls = 0;
    const cache = createFreezeCache(
      async () => {
        calls++;
        return JSON.stringify({ "acme/api:main": calls === 1 ? "Freeze 1" : "Freeze 2" });
      },
      { ttlMs: 60_000, now: () => clock },
    );

    const first = await cache.fetch("check-freezes");
    expect(first.get("acme/api:main")).toBe("Freeze 1");
    expect(cache.peek("check-freezes").get("acme/api:main")).toBe("Freeze 1");
    expect(calls).toBe(1);

    clock += 30_000;
    const second = await cache.fetch("check-freezes");
    expect(second.get("acme/api:main")).toBe("Freeze 1");
    expect(calls).toBe(1);

    clock += 31_000;
    const third = await cache.fetch("check-freezes");
    expect(third.get("acme/api:main")).toBe("Freeze 2");
    expect(calls).toBe(2);
  });

  test("keeps last good result on failure and retries after backoff", async () => {
    let clock = 1_000;
    let shouldFail = false;
    let calls = 0;
    const cache = createFreezeCache(
      async () => {
        calls++;
        if (shouldFail) throw new Error("network down");
        return JSON.stringify({ "acme/api:main": "Code freeze" });
      },
      { ttlMs: 60_000, errorRetryMs: 10_000, now: () => clock },
    );

    expect((await cache.fetch("check-freezes")).get("acme/api:main")).toBe("Code freeze");

    shouldFail = true;
    clock += 61_000;
    expect((await cache.fetch("check-freezes")).get("acme/api:main")).toBe("Code freeze");
    expect(calls).toBe(2);

    // Within error backoff: doesn't re-run.
    clock += 5_000;
    expect((await cache.fetch("check-freezes")).get("acme/api:main")).toBe("Code freeze");
    expect(calls).toBe(2);

    // After error backoff: recovers.
    shouldFail = false;
    clock += 6_000;
    expect((await cache.fetch("check-freezes")).get("acme/api:main")).toBe("Code freeze");
    expect(calls).toBe(3);
  });

  test("returns empty map when command is unset", async () => {
    let calls = 0;
    const cache = createFreezeCache(async () => {
      calls++;
      return "{}";
    });
    expect((await cache.fetch(undefined)).size).toBe(0);
    expect(calls).toBe(0);
  });

  test("persists last good result across restarts when the hook fails on startup", async () => {
    const dir = mkdtempSync(join(tmpdir(), "relay-freeze-test-"));
    const cachePath = join(dir, "frozen-branches.json");
    try {
      const writer = createFreezeCache(async () => JSON.stringify({ "acme/api:main": "Holiday freeze" }), { cachePath });
      expect((await writer.fetch("check-freezes")).get("acme/api:main")).toBe("Holiday freeze");

      // Fresh process: peek sees persisted freezes immediately, and a failing first fetch keeps them.
      let calls = 0;
      const restarted = createFreezeCache(
        async () => {
          calls++;
          throw new Error("vpn down");
        },
        { cachePath },
      );
      expect(restarted.peek("check-freezes").get("acme/api:main")).toBe("Holiday freeze");
      expect((await restarted.fetch("check-freezes")).get("acme/api:main")).toBe("Holiday freeze");
      expect(calls).toBe(1);

      // A different command ignores the stale persisted entry.
      expect(restarted.peek("other-command").size).toBe(0);

      // When a later fetch succeeds with no freezes, the persisted cache clears too.
      const lifted = createFreezeCache(async () => "{}", { cachePath });
      expect((await lifted.fetch("check-freezes")).size).toBe(0);

      const afterLift = createFreezeCache(
        async () => {
          throw new Error("offline");
        },
        { cachePath },
      );
      expect((await afterLift.fetch("check-freezes")).size).toBe(0);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("ignores a corrupted disk cache file", async () => {
    const dir = mkdtempSync(join(tmpdir(), "relay-freeze-test-"));
    const cachePath = join(dir, "frozen-branches.json");
    try {
      writeFileSync(cachePath, "{not valid json", "utf8");
      const cache = createFreezeCache(async () => JSON.stringify({ "acme/api:main": "Freeze" }), { cachePath });
      expect(cache.peek("check-freezes").size).toBe(0);
      expect((await cache.fetch("check-freezes")).get("acme/api:main")).toBe("Freeze");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
