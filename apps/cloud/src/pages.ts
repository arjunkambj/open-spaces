// The web pages: the home page and the share pages. Plain HTML made here, with inline styles,
// no scripts and nothing loaded from anywhere else. Every value from the bucket is escaped.

import { isObject } from "./bucket.ts";

const SHARE_TOKEN = /^[A-Za-z0-9_-]{32}$/;

const HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "X-Robots-Tag": "noindex",
};

export function homePage(): Response {
  const body = `
<h1>This is your own Spaces server.</h1>
<p>It runs on your Cloudflare account and reads the copy of your library that the Spaces app keeps in your R2 bucket.</p>
<ul>
  <li><strong>AI tools.</strong> Claude, ChatGPT and other AI tools can read your meetings and daily tasks here while your Mac is off. They need your password (the <code>SPACES_TOKEN</code> you set).</li>
  <li><strong>Share links.</strong> When you share a meeting from the app, its notes are shown here, read-only.</li>
</ul>
<p class="muted">Nothing from your library is shown on this page.</p>`;
  return page("Your Spaces server", body, 200, "public, max-age=300");
}

/** The page for one share link, or the "doesn't work" page. */
export async function sharePage(bucket: R2Bucket, token: string): Promise<Response> {
  const shared = SHARE_TOKEN.test(token) ? await readShared(bucket, token) : null;
  if (!shared) return notFound();
  const list = (items: string[]) => `<ul>${items.map((item) => `<li>${escape(item)}</li>`).join("")}</ul>`;
  const sections: string[] = [];
  if (shared.summary) sections.push(`<h2>Summary</h2><p>${escape(shared.summary)}</p>`);
  if (shared.keyPoints.length) sections.push(`<h2>Key points</h2>${list(shared.keyPoints)}`);
  if (shared.decisions.length) sections.push(`<h2>Decisions</h2>${list(shared.decisions)}`);
  if (shared.actionItems.length) {
    const items = shared.actionItems
      .map(
        (item) =>
          `<li class="${item.done ? "done" : ""}"><span class="box" aria-hidden="true">${item.done ? "✓" : ""}</span>` +
          `<span class="hidden">${item.done ? "Done: " : "To do: "}</span>` +
          `<span>${escape(item.text)}${item.owner ? ` <span class="owner">${escape(item.owner)}</span>` : ""}</span></li>`,
      )
      .join("");
    sections.push(`<h2>Action items</h2><ul class="actions">${items}</ul>`);
  }
  if (shared.userNotes.trim()) sections.push(`<h2>Notes</h2><div class="notes">${escape(shared.userNotes.trim())}</div>`);
  if (sections.length === 0) sections.push(`<p class="muted">This meeting has no notes yet.</p>`);

  const body = `
<p class="muted">Meeting notes</p>
<h1>${escape(shared.title)}</h1>
<p class="muted">${when(shared.startedAt, shared.endedAt)}</p>
${sections.join("\n")}
<footer>Shared from Spaces${shared.sharedAt ? ` on ${time(shared.sharedAt, false)}` : ""}. This is a read-only copy of the notes.</footer>`;
  return page(shared.title, body, 200, "private, max-age=60");
}

export function notFound(): Response {
  const body = `
<h1>This link doesn't work.</h1>
<p>It may have been turned off. Ask the person who sent it for a new one.</p>`;
  return page("Link not found", body, 404, "no-store");
}

// MARK: - Reading a share

interface Shared {
  title: string;
  startedAt: string;
  endedAt?: string;
  summary: string;
  keyPoints: string[];
  decisions: string[];
  actionItems: { text: string; owner?: string; done: boolean }[];
  userNotes: string;
  sharedAt?: string;
}

/** `shared/<token>.json`, or `null` when it is missing or not in the expected form. */
async function readShared(bucket: R2Bucket, token: string): Promise<Shared | null> {
  const object = await bucket.get(`shared/${token}.json`);
  if (!object) return null;
  let raw: unknown;
  try {
    raw = JSON.parse(await object.text());
  } catch {
    return null;
  }
  if (!isObject(raw) || raw.format !== 1 || typeof raw.title !== "string" || !isDate(raw.startedAt)) return null;
  const strings = (value: unknown) =>
    Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
  const actionItems = Array.isArray(raw.actionItems)
    ? raw.actionItems.flatMap((item) =>
        isObject(item) && typeof item.text === "string"
          ? [{ text: item.text, done: item.done === true, ...(typeof item.owner === "string" ? { owner: item.owner } : {}) }]
          : [],
      )
    : [];
  return {
    title: raw.title.trim() || "Untitled meeting",
    startedAt: raw.startedAt,
    ...(isDate(raw.endedAt) ? { endedAt: raw.endedAt } : {}),
    summary: typeof raw.summary === "string" ? raw.summary : "",
    keyPoints: strings(raw.keyPoints),
    decisions: strings(raw.decisions),
    actionItems,
    userNotes: typeof raw.userNotes === "string" ? raw.userNotes : "",
    ...(isDate(raw.sharedAt) ? { sharedAt: raw.sharedAt } : {}),
  };
}

function isDate(value: unknown): value is string {
  return typeof value === "string" && !Number.isNaN(Date.parse(value));
}

// MARK: - HTML

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

/** "17 Nov 2026, 09:30 UTC", in a <time> element that holds the exact moment. */
function time(iso: string, withClock = true): string {
  const date = new Date(iso);
  const day = `${date.getUTCDate()} ${MONTHS[date.getUTCMonth()]} ${date.getUTCFullYear()}`;
  const clock = `${String(date.getUTCHours()).padStart(2, "0")}:${String(date.getUTCMinutes()).padStart(2, "0")} UTC`;
  return `<time datetime="${escape(date.toISOString())}">${withClock ? `${day}, ${clock}` : day}</time>`;
}

function when(startedAt: string, endedAt: string | undefined): string {
  if (!endedAt) return time(startedAt);
  const minutes = Math.max(0, Math.round((Date.parse(endedAt) - Date.parse(startedAt)) / 60_000));
  return `${time(startedAt)} · ${minutes} min`;
}

function escape(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function page(title: string, body: string, status: number, cache: string): Response {
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>${escape(title)}</title>
<style>
:root { --bg: #fbfaf8; --text: #1d1c1a; --muted: #6b6862; --line: #e6e3de; --accent: #2f6f4f; --card: #ffffff; }
@media (prefers-color-scheme: dark) {
  :root { --bg: #161615; --text: #ecebe8; --muted: #a09d97; --line: #2f2e2b; --accent: #7cc49f; --card: #1f1f1d; }
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 17px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif; -webkit-text-size-adjust: 100%; }
main { max-width: 680px; margin: 0 auto; padding: 40px 20px 56px; overflow-wrap: anywhere; }
h1 { font-size: 1.75rem; line-height: 1.25; margin: 0 0 6px; letter-spacing: -0.01em; }
h2 { font-size: 0.8rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); margin: 32px 0 8px; padding-top: 20px; border-top: 1px solid var(--line); }
p { margin: 0 0 12px; }
ul { margin: 0; padding-left: 1.2em; }
li { margin: 4px 0; }
code { font: 0.9em ui-monospace, SFMono-Regular, Menlo, monospace; }
.muted { color: var(--muted); font-size: 0.95rem; margin-bottom: 4px; }
.actions { list-style: none; padding: 0; }
.actions li { display: flex; gap: 10px; align-items: flex-start; }
.box { flex: none; width: 18px; height: 18px; margin-top: 4px; border: 1.5px solid var(--muted); border-radius: 5px; font-size: 13px; line-height: 15px; text-align: center; color: var(--card); }
.done .box { background: var(--accent); border-color: var(--accent); }
.done { color: var(--muted); }
.owner { display: inline-block; font-size: 0.85rem; color: var(--muted); border: 1px solid var(--line); border-radius: 999px; padding: 0 8px; margin-left: 4px; }
.notes { white-space: pre-wrap; background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 14px 16px; }
.hidden { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
footer { margin-top: 40px; padding-top: 16px; border-top: 1px solid var(--line); color: var(--muted); font-size: 0.85rem; }
</style>
</head>
<body>
<main>${body}
</main>
</body>
</html>
`;
  return new Response(html, { status, headers: { ...HEADERS, "Cache-Control": cache } });
}
