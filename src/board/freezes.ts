import { execFile } from "node:child_process";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { FREEZE_CACHE_PATH } from "../paths.ts";
import type { PullRequest } from "./github.ts";

/** How long a successful freeze lookup stays cached before running the hook again. */
export const FREEZE_CACHE_TTL_MS = 10 * 60 * 1000;
/** How long to wait before retrying after the hook fails, so errors don't hammer every refresh. */
export const FREEZE_ERROR_RETRY_MS = 60 * 1000;
const FREEZE_COMMAND_TIMEOUT_MS = 15_000;
const DEFAULT_REASON = "Code freeze";

/**
 * Parses a freeze hook's JSON stdout: an object mapping `"owner/repo:branch"` (or `"owner/repo"`
 * to freeze every branch) to a short reason. Keys are lowercased for case-insensitive matching.
 */
export function parseFrozenBranches(stdout: string): Map<string, string> {
  return toFreezeMap(JSON.parse(stdout));
}

/**
 * Reason the PR's target branch is frozen, or null when it isn't. Checks `"owner/repo:branch"`
 * first, then `"owner/repo"` for repo-wide freezes.
 */
export function frozenBranchReason(pr: Pick<PullRequest, "repo" | "baseBranch">, frozen: ReadonlyMap<string, string>): string | null {
  if (frozen.size === 0) return null;
  const repo = pr.repo.toLowerCase();
  if (pr.baseBranch) {
    const byBranch = frozen.get(`${repo}:${pr.baseBranch.toLowerCase()}`);
    if (byBranch) return byBranch;
  }
  return frozen.get(repo) ?? null;
}

function runShellCommand(command: string, timeoutMs: number): Promise<string> {
  const { promise, resolve, reject } = Promise.withResolvers<string>();
  execFile("/bin/sh", ["-c", command], { encoding: "utf8", timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024 }, (error, stdout, stderr) => {
    if (error) reject(new Error(stderr.trim() || error.message));
    else resolve(stdout);
  });
  return promise;
}

export interface FreezeCache {
  fetch: (command: string | undefined) => Promise<ReadonlyMap<string, string>>;
  peek: (command: string | undefined) => ReadonlyMap<string, string>;
}

const EMPTY: ReadonlyMap<string, string> = new Map();

function toFreezeMap(parsed: unknown): Map<string, string> {
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("frozenBranchesCommand must print a JSON object");
  }
  const map = new Map<string, string>();
  for (const [rawKey, rawValue] of Object.entries(parsed)) {
    const key = rawKey.trim().toLowerCase();
    if (!key) continue;
    if (typeof rawValue === "string") {
      map.set(key, rawValue.trim() || DEFAULT_REASON);
    } else if (rawValue === true) {
      map.set(key, DEFAULT_REASON);
    }
  }
  return map;
}

function loadPersistedCache(cachePath: string, command: string): ReadonlyMap<string, string> | null {
  try {
    const raw = JSON.parse(readFileSync(cachePath, "utf8")) as { command?: unknown; branches?: unknown };
    if (raw.command !== command) return null;
    return toFreezeMap(raw.branches);
  } catch {
    return null;
  }
}

function savePersistedCache(cachePath: string, command: string, branches: ReadonlyMap<string, string>): void {
  try {
    mkdirSync(dirname(cachePath), { recursive: true });
    const tmp = `${cachePath}.${process.pid}.tmp`;
    writeFileSync(tmp, JSON.stringify({ command, branches: Object.fromEntries(branches) }), "utf8");
    renameSync(tmp, cachePath);
  } catch {
    // Disk persistence is best-effort; in-memory caching still protects the running process.
  }
}

/**
 * Caches a configured `frozenBranchesCommand`'s output in memory and optionally on disk.
 * Concurrent callers share one in-flight run, and a transient failure keeps the last good result
 * (even across restarts when `cachePath` is set) so an unreachable hook never drops active freezes.
 */
export function createFreezeCache(
  run: (command: string) => Promise<string> = (command) => runShellCommand(command, FREEZE_COMMAND_TIMEOUT_MS),
  options: { ttlMs?: number; errorRetryMs?: number; now?: () => number; cachePath?: string } = {},
): FreezeCache {
  const ttlMs = options.ttlMs ?? FREEZE_CACHE_TTL_MS;
  const errorRetryMs = options.errorRetryMs ?? FREEZE_ERROR_RETRY_MS;
  const now = options.now ?? (() => Date.now());
  const cachePath = options.cachePath;

  let cachedCommand: string | null = null;
  let cachedMap: ReadonlyMap<string, string> = EMPTY;
  let expiresAt = 0;
  let inFlight: { command: string; promise: Promise<ReadonlyMap<string, string>> } | null = null;

  function hydrate(command: string): void {
    if (cachedCommand === command) return;
    cachedCommand = command;
    cachedMap = (cachePath ? loadPersistedCache(cachePath, command) : null) ?? EMPTY;
    expiresAt = 0;
  }

  function peek(command: string | undefined): ReadonlyMap<string, string> {
    const trimmed = command?.trim();
    if (!trimmed) return EMPTY;
    hydrate(trimmed);
    return cachedMap;
  }

  async function fetch(command: string | undefined): Promise<ReadonlyMap<string, string>> {
    const trimmed = command?.trim();
    if (!trimmed) {
      cachedCommand = null;
      cachedMap = EMPTY;
      expiresAt = 0;
      return EMPTY;
    }
    hydrate(trimmed);
    if (now() < expiresAt) return cachedMap;
    if (inFlight && inFlight.command === trimmed) return inFlight.promise;
    const runFetch = async (): Promise<ReadonlyMap<string, string>> => {
      try {
        const next = parseFrozenBranches(await run(trimmed));
        cachedCommand = trimmed;
        cachedMap = next;
        expiresAt = now() + ttlMs;
        if (cachePath) savePersistedCache(cachePath, trimmed, next);
        return next;
      } catch (error) {
        console.error("board freezes: command failed:", error instanceof Error ? error.message : String(error));
        hydrate(trimmed);
        expiresAt = now() + errorRetryMs;
        return cachedMap;
      } finally {
        if (inFlight?.promise === promise) inFlight = null;
      }
    };
    const promise = runFetch();

    inFlight = { command: trimmed, promise };
    return promise;
  }

  return { fetch, peek };
}

const defaultCache = createFreezeCache(undefined, { cachePath: FREEZE_CACHE_PATH });

export function fetchFrozenBranches(command: string | undefined): Promise<ReadonlyMap<string, string>> {
  return defaultCache.fetch(command);
}

export function peekFrozenBranches(command: string | undefined): ReadonlyMap<string, string> {
  return defaultCache.peek(command);
}
