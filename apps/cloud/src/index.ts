// Your own Spaces server. It reads the R2 bucket the Spaces app copies your library to, and
// answers four kinds of request:
//
//   GET  /              a short page that says what this is
//   GET  /api/status    for the Mac app: is the server set up, and which library is in the bucket
//   POST /mcp           AI tools (MCP); the password goes in the Authorization header,
//   POST /mcp/<token>   or at the end of the address, for tools that only take an address
//   GET  /s/<token>     a shared meeting's notes, for anyone with the link

import { type Env, Plain, readLabel } from "./bucket.ts";
import { failure, handleMCP } from "./mcp.ts";
import { homePage, notFound, sharePage } from "./pages.ts";

/** A shorter password could be guessed by trying many. */
const MIN_TOKEN_LENGTH = 32;

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;

    if (path === "/" && request.method === "GET") return homePage();

    const share = /^\/s\/([^/]+)$/.exec(path);
    if (share && request.method === "GET") {
      if (!env.BUCKET) return notFound();
      return sharePage(env.BUCKET, share[1]!);
    }

    if (path === "/api/status") {
      if (request.method !== "GET") return text("Use GET for this address.", 405, { Allow: "GET" });
      const problem = await checkAccess(request, env, null);
      if (problem) return problem;
      try {
        const label = await readLabel(env.BUCKET!);
        return json({ ok: true, library: label?.library ?? null, locked: label?.locked ?? false });
      } catch (error) {
        return json({ ok: false, error: error instanceof Plain ? error.message : "The bucket could not be read." }, 500);
      }
    }

    const mcp = /^\/mcp(?:\/([^/]+))?\/?$/.exec(path);
    if (mcp) {
      if (request.method !== "POST") {
        return text("AI tools talk to this address with POST. There is nothing to see here.", 405, { Allow: "POST" });
      }
      const problem = await checkAccess(request, env, mcp[1] ?? null);
      if (problem) return problem;
      return handleMCP(request, env.BUCKET!);
    }

    return text("There is nothing at this address.", 404);
  },
} satisfies ExportedHandler<Env>;

/**
 * Checks that the server is set up and the request carries the password, in the Authorization
 * header or as the last part of the address. Returns the answer to send when not, else `null`.
 */
async function checkAccess(request: Request, env: Env, fromPath: string | null): Promise<Response | null> {
  const isMCP = new URL(request.url).pathname.startsWith("/mcp");
  const refuse = (message: string, status: number) =>
    isMCP ? json(failure(null, -32001, message), status) : json({ ok: false, error: message }, status);

  const token = env.SPACES_TOKEN?.trim() ?? "";
  if (!token) {
    return refuse(
      "This server has no password yet. Its owner needs to set the SPACES_TOKEN secret in Cloudflare " +
        "(wrangler secret put SPACES_TOKEN), then try again.",
      503,
    );
  }
  if (token.length < MIN_TOKEN_LENGTH) {
    return refuse(
      `The SPACES_TOKEN secret is too short. Its owner needs to set one of at least ${MIN_TOKEN_LENGTH} ` +
        "characters, for example from: openssl rand -hex 32",
      503,
    );
  }
  if (!env.BUCKET) {
    return refuse("This server is not connected to an R2 bucket. Its owner needs to add the BUCKET binding.", 503);
  }

  const header = request.headers.get("Authorization");
  const bearer = header?.match(/^Bearer\s+(.+)$/i)?.[1]?.trim();
  let given = bearer ?? null;
  if (given === null && fromPath !== null) {
    try {
      given = decodeURIComponent(fromPath);
    } catch {
      given = null;
    }
  }
  if (given === null) return refuse("This address needs your Spaces password (SPACES_TOKEN).", 401);
  if (!(await sameText(given, token))) return refuse("The password is not right.", 401);
  return null;
}

/** Compares two strings in a time that does not depend on where they differ. */
async function sameText(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [x, y] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  return crypto.subtle.timingSafeEqual(x, y);
}

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

function text(message: string, status: number, headers: Record<string, string> = {}): Response {
  return new Response(message + "\n", {
    status,
    headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store", ...headers },
  });
}
