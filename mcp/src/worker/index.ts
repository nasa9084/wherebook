import {
  AuthorizationError,
  CimdFetchError,
  OAuthProvider,
  type ConsentDescription,
  type OAuthHelpers,
} from "@cloudflare/workers-oauth-provider";
import { handleMcpRequest } from "../core/http";
import { LocationRepository } from "../core/repository";
import { SERVER_NAME, SERVER_VERSION } from "../core/tools";
import { createStore } from "../storage/config";

/**
 * Wherebook MCP on Cloudflare Workers. The Worker is its own OAuth authorization server
 * (@cloudflare/workers-oauth-provider), so claude.ai and other MCP clients can connect to `/mcp`.
 * Signing in is a single owner password (the OWNER_PASSWORD secret) on the consent page
 */

export interface Env {
  OAUTH_KV: KVNamespace;
  OAUTH_PROVIDER: OAuthHelpers;
  OWNER_PASSWORD?: string;
  TIME_ZONE?: string;
  BACKUP_BUCKET?: R2Bucket;
  [key: string]: unknown;
}

const MCP_PATH = "/mcp";
const MIN_PASSWORD_LENGTH = 12;
const MAX_FAILURES = 10;
const FAILURE_WINDOW_SECONDS = 15 * 60;

// Kept per isolate so the decoded months are reused between requests
let repository: { key: string; value: LocationRepository } | undefined;

function repositoryFor(env: Env): LocationRepository {
  const key = JSON.stringify([env.STORAGE, env.BACKUP_PREFIX, env.S3_ENDPOINT, env.S3_BUCKET, env.GDRIVE_FOLDER_ID]);
  if (!repository || repository.key !== key) {
    repository = { key, value: new LocationRepository(createStore(env)) };
  }
  return repository.value;
}

const mcpHandler: ExportedHandler<Env> = {
  async fetch(request, env) {
    try {
      return await handleMcpRequest(request as unknown as globalThis.Request, repositoryFor(env), {
        timeZone: env.TIME_ZONE || "UTC",
      }) as unknown as Response;
    } catch (error) {
      console.error(error);
      return new Response("internal error\n", { status: 500 });
    }
  },
};

// ---------------------------------------------------------------------------------------------
// Sign-in and consent page

const escape = (value: string) => value.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

function page(title: string, body: string, status = 200, headers = new Headers()): Response {
  headers.set("Content-Type", "text/html; charset=utf-8");
  headers.set("X-Frame-Options", "DENY");
  headers.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https: http://localhost:* http://127.0.0.1:*; frame-ancestors 'none'");
  headers.set("Cache-Control", "no-store");
  return new Response(
    `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escape(title)}</title>
<style>
body{font-family:system-ui,sans-serif;max-width:32rem;margin:3rem auto;padding:0 1rem;line-height:1.6;color:#222}
input[type=password]{width:100%;padding:.5rem;font-size:1rem;box-sizing:border-box}
button{padding:.5rem 1.2rem;font-size:1rem;margin-right:.5rem}
.warn{background:#fff4d6;padding:.5rem .8rem;border-radius:6px}
.muted{color:#666;font-size:.9rem}
</style></head><body>${body}</body></html>`,
    { status, headers },
  );
}

function consentPage(details: ConsentDescription, handle: string, headers: Headers): Response {
  const name = escape(details.clientName);
  const origin = details.clientDomain
    ? `Published by <strong>${escape(details.clientDomain)}</strong>.`
    : "This app registered itself; its name is not verified.";
  return page(
    `Authorize ${details.clientName}`,
    `<h1>Wherebook MCP</h1>
<p>Allow <strong>${name}</strong> to read your Wherebook location history?</p>
<p>${origin} Access will be sent to <strong>${escape(details.redirectHost)}</strong>.</p>
${details.redirectIsLoopback ? '<p class="warn"><strong>This sends access to an app on your computer.</strong> Continue only if you just started signing in from it.</p>' : ""}
<form method="post">
<input type="hidden" name="handle" value="${escape(handle)}">
<p><label>Owner password<br><input type="password" name="password" autocomplete="current-password" autofocus></label></p>
<p><button name="decision" value="approve">Allow</button><button name="decision" value="deny">Deny</button></p>
</form>
<p class="muted">The password is the OWNER_PASSWORD secret of this Worker.</p>`,
    200,
    headers,
  );
}

async function passwordMatches(given: string, expected: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(given)),
    crypto.subtle.digest("SHA-256", encoder.encode(expected)),
  ]);
  return crypto.subtle.timingSafeEqual(a, b);
}

async function authorize(request: Request, env: Env): Promise<Response> {
  const oauth = env.OAUTH_PROVIDER;
  if (!env.OWNER_PASSWORD || env.OWNER_PASSWORD.length < MIN_PASSWORD_LENGTH) {
    return page(
      "Not set up",
      `<h1>Wherebook MCP is not set up</h1><p>Set the <code>OWNER_PASSWORD</code> secret (at least ${MIN_PASSWORD_LENGTH} characters) on this Worker, then try again.</p>`,
      503,
    );
  }

  if (request.method === "GET") {
    const authRequest = await oauth.parseAuthRequest(request);
    const details = await oauth.describeConsent(authRequest);
    const consent = await oauth.beginConsent(authRequest);
    return consentPage(details, consent.handle, consent.headers);
  }
  if (request.method !== "POST") return new Response("method not allowed\n", { status: 405 });

  const form = await request.formData();
  const handle = String(form.get("handle") ?? "");
  if (form.get("decision") !== "approve") {
    const denied = await oauth.denyConsent(request, handle);
    denied.headers.set("Location", denied.redirectTo);
    return new Response(null, { status: 302, headers: denied.headers });
  }

  // A small lock-out against guessing: at most MAX_FAILURES wrong passwords per address in the window
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
  const failureKey = `owner-login-failures:${ip}`;
  const failures = Number((await env.OAUTH_KV.get(failureKey)) ?? 0);
  if (failures >= MAX_FAILURES) {
    return page("Too many attempts", "<h1>Too many attempts</h1><p>Wait 15 minutes and start signing in again.</p>", 429);
  }
  if (!(await passwordMatches(String(form.get("password") ?? ""), env.OWNER_PASSWORD))) {
    await env.OAUTH_KV.put(failureKey, String(failures + 1), { expirationTtl: FAILURE_WINDOW_SECONDS });
    // The handle was not used, so going back to the form and trying again still works
    return page("Wrong password", "<h1>Wrong password</h1><p>Go back and enter the password again.</p>", 401);
  }

  const approved = await oauth.approveConsent(request, handle);
  const { redirectTo } = await oauth.completeAuthorization({
    request: approved.request,
    userId: "owner",
    metadata: {},
    scope: approved.request.scope,
    props: { user: "owner" },
  });
  approved.headers.set("Location", redirectTo);
  return new Response(null, { status: 302, headers: approved.headers });
}

const defaultHandler: ExportedHandler<Env> = {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/authorize") return await authorize(request, env);
    } catch (error) {
      if (error instanceof AuthorizationError && error.redirectTo) return Response.redirect(error.redirectTo, 302);
      if (error instanceof AuthorizationError || error instanceof CimdFetchError) {
        const message = error instanceof AuthorizationError ? error.description : "This app could not be verified.";
        return page("Cannot sign in", `<h1>Cannot sign in</h1><p>${escape(message ?? "The request is not valid.")}</p><p>Start connecting again from the app.</p>`, 400);
      }
      throw error;
    }
    if (url.pathname === "/") {
      return page(
        "Wherebook MCP",
        `<h1>Wherebook MCP</h1><p>${SERVER_NAME} ${SERVER_VERSION}. Add <code>${escape(url.origin + MCP_PATH)}</code> as a custom connector in your MCP client.</p>`,
      );
    }
    return new Response("not found\n", { status: 404 });
  },
};

// ---------------------------------------------------------------------------------------------
// The OAuth provider needs the public URL of the resource, which is only known from requests
// (the Worker may run on workers.dev or a custom domain), so it is built for each origin

const providers = new Map<string, OAuthProvider<Env>>();

function providerFor(origin: string): OAuthProvider<Env> {
  let provider = providers.get(origin);
  if (!provider) {
    provider = new OAuthProvider<Env>({
      apiRoute: MCP_PATH,
      apiHandler: mcpHandler as never,
      defaultHandler: defaultHandler as never,
      authorizeEndpoint: "/authorize",
      tokenEndpoint: "/token",
      clientRegistrationEndpoint: "/register",
      clientIdMetadataDocumentEnabled: true,
      accessTokenTTL: 60 * 60,
      refreshTokenTTL: 30 * 24 * 60 * 60,
      refreshTokenIdleTTL: 30 * 24 * 60 * 60,
      resourceMetadata: {
        resource: `${origin}${MCP_PATH}`,
        authorization_servers: [origin],
        resource_name: "Wherebook location history",
      },
    });
    providers.set(origin, provider);
  }
  return provider;
}

export default {
  fetch(request, env, ctx) {
    return providerFor(new URL(request.url).origin).fetch(request as never, env, ctx as never) as unknown as Promise<Response>;
  },
} satisfies ExportedHandler<Env>;
