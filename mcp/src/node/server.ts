import { serve } from "@hono/node-server";
import { timingSafeEqual } from "node:crypto";
import { handleMcpRequest } from "../core/http";
import { LocationRepository } from "../core/repository";
import { isValidTimeZone } from "../core/time";
import { SERVER_NAME, SERVER_VERSION } from "../core/tools";
import { createStore } from "../storage/config";

/**
 * The MCP server as a plain HTTP service, for a container (Kubernetes, Docker).
 * It has no OAuth of its own: put it behind something that authenticates (Cloudflare Access and an
 * MCP portal, for example), or set MCP_AUTH_TOKEN to require a fixed bearer token
 */

const env = process.env;
const port = Number(env.PORT ?? 8080);
const mcpPath = env.MCP_PATH ?? "/mcp";
const timeZone = env.TIME_ZONE ?? "UTC";
const authToken = env.MCP_AUTH_TOKEN ?? "";

if (!isValidTimeZone(timeZone)) {
  console.error(`unknown TIME_ZONE "${timeZone}"`);
  process.exit(1);
}

let repository: LocationRepository;
try {
  repository = new LocationRepository(createStore(env), {
    listTtlMs: Number(env.LIST_CACHE_SECONDS ?? 60) * 1000,
  });
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exit(1);
}

function authorized(request: Request): boolean {
  if (!authToken) return true;
  const header = request.headers.get("authorization") ?? "";
  const expected = Buffer.from(`Bearer ${authToken}`);
  const given = Buffer.from(header);
  return given.length === expected.length && timingSafeEqual(given, expected);
}

const server = serve({
  port,
  hostname: env.HOST ?? "0.0.0.0",
  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/healthz") return new Response("ok\n");
    if (url.pathname !== mcpPath) return new Response("not found\n", { status: 404 });
    if (!authorized(request)) {
      return new Response("unauthorized\n", { status: 401, headers: { "WWW-Authenticate": "Bearer" } });
    }
    try {
      return await handleMcpRequest(request, repository, { timeZone });
    } catch (error) {
      console.error(error);
      return new Response("internal error\n", { status: 500 });
    }
  },
});

console.log(`${SERVER_NAME} MCP ${SERVER_VERSION} on :${port}${mcpPath}, reading ${repository.store.description}`);

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    server.close();
    process.exit(0);
  });
}
