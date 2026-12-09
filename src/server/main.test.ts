import { afterAll, beforeAll, expect, test } from "bun:test";
import { createServer, request, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { loadToken } from "../token.ts";
import { handleRequest } from "./main.ts";

let server: Server;
let port: number;

beforeAll(async () => {
  server = createServer(handleRequest);
  const { promise, resolve } = Promise.withResolvers<void>();
  server.listen(0, "127.0.0.1", resolve);
  await promise;
  port = (server.address() as AddressInfo).port;
});

afterAll(() => server.close());

/** Calls the test server over loopback; `host` overrides the Host header, as a rebinding page's would. */
function call(method: string, path: string, headers: Record<string, string> = {}, body?: unknown): Promise<{ status: number; body: unknown }> {
  const { promise, resolve, reject } = Promise.withResolvers<{ status: number; body: unknown }>();
  const req = request({ host: "127.0.0.1", port, method, path, headers: { host: `localhost:${port}`, ...headers } }, (res) => {
    let raw = "";
    res.on("data", (chunk) => (raw += chunk));
    res.on("end", () => resolve({ status: res.statusCode ?? 0, body: JSON.parse(raw) }));
  });
  req.on("error", reject);
  if (body !== undefined) req.setHeader("content-type", "application/json");
  req.end(body === undefined ? undefined : JSON.stringify(body));
  return promise;
}

const review = (headers: Record<string, string>) => call("POST", "/api/board/actions/review", headers, { pr: "acme/api#1" });

test("the board's endpoints need relay's token", async () => {
  expect((await call("GET", "/api/board")).status).toBe(401);
  expect((await call("GET", "/api/board/events")).status).toBe(401);
  expect(await review({})).toEqual({ status: 401, body: { error: "unauthorized" } });
  expect((await review({ authorization: "Bearer not-the-token" })).status).toBe(401);
});

test("and reject DNS-rebound Host headers, whatever the token", async () => {
  const token = `Bearer ${loadToken()}`;
  for (const badHost of [`evil.example:${port}`, `10.attacker.example:${port}`, `192.168.attacker.example:${port}`]) {
    const rebound = { host: badHost, authorization: token };
    expect(await review(rebound)).toEqual({ status: 403, body: { error: "the board only answers local, LAN, or Tailscale requests" } });
    expect((await call("GET", "/api/board", rebound)).status).toBe(403);
    expect((await call("GET", "/api/board/events", rebound)).status).toBe(403);
  }
  for (const goodHost of [`127.0.0.1:${port}`, `[::1]:${port}`, `100.64.0.5:${port}`, `192.168.1.5:${port}`, `my-mac.ts.net:${port}`]) {
    const res = await review({ host: goodHost, authorization: token });
    expect(res.status).toBe(404);
  }
});

test("with the token, an action reaches the board", async () => {
  const authorized = { authorization: `Bearer ${loadToken()}` };
  expect(await review(authorized)).toEqual({ status: 404, body: { error: "no omp session is in charge of acme/api#1" } });
  expect((await call("POST", "/api/board/actions/deploy", authorized, { pr: "acme/api#1" })).body).toEqual({ error: "no such action: deploy" });
  expect(await call("POST", "/api/board/actions/review", authorized, { pr: "not a pr" })).toEqual({
    status: 400,
    body: { error: "not a pull request: not a pr (use a PR URL or owner/repo#number)" },
  });
  expect((await call("GET", "/api/board/actions/review", authorized)).status).toBe(405);
});

test("the old board page is gone", async () => {
  expect((await call("GET", "/board")).status).toBe(404);
});
