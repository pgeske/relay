import { execFile } from "node:child_process";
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
  const parsed: unknown = JSON.parse(stdout);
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

/**
 * Caches a configured `frozenBranchesCommand`'s output in memory. Concurrent callers share one
 * in-flight run, and a transient failure keeps the last good result so a flaky hook never breaks
 * the board.
 */
export function createFreezeCache(
  run: (command: string) => Promise<string> = (command) => runShellCommand(command, FREEZE_COMMAND_TIMEOUT_MS),
  options: { ttlMs?: number; errorRetryMs?: number; now?: () => number } = {},
): FreezeCache {
  const ttlMs = options.ttlMs ?? FREEZE_CACHE_TTL_MS;
  const errorRetryMs = options.errorRetryMs ?? FREEZE_ERROR_RETRY_MS;
  const now = options.now ?? (() => Date.now());

  let cachedCommand: string | null = null;
  let cachedMap: ReadonlyMap<string, string> = EMPTY;
  let expiresAt = 0;
  let inFlight: { command: string; promise: Promise<ReadonlyMap<string, string>> } | null = null;

  function peek(command: string | undefined): ReadonlyMap<string, string> {
    if (!command || cachedCommand !== command) return EMPTY;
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
    if (cachedCommand === trimmed && now() < expiresAt) return cachedMap;
    if (inFlight && inFlight.command === trimmed) return inFlight.promise;
    const runFetch = async (): Promise<ReadonlyMap<string, string>> => {
      try {
        const next = parseFrozenBranches(await run(trimmed));
        cachedCommand = trimmed;
        cachedMap = next;
        expiresAt = now() + ttlMs;
        return next;
      } catch (error) {
        console.error("board freezes: command failed:", error instanceof Error ? error.message : String(error));
        if (cachedCommand !== trimmed) {
          cachedCommand = trimmed;
          cachedMap = EMPTY;
        }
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

const defaultCache = createFreezeCache();

export function fetchFrozenBranches(command: string | undefined): Promise<ReadonlyMap<string, string>> {
  return defaultCache.fetch(command);
}

export function peekFrozenBranches(command: string | undefined): ReadonlyMap<string, string> {
  return defaultCache.peek(command?.trim());
}
