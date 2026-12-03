# Your own Spaces server (optional)

The Spaces app can keep a copy of your library in a storage bucket you own (see [docs/cloud.md](../../docs/cloud.md)). If that bucket is on Cloudflare R2, you can also run this small server on your own Cloudflare account. It reads the same bucket and adds two things:

- **AI tools while your Mac is off.** Claude.ai, ChatGPT, Claude Code or an AI app on your phone can read your meetings and daily tasks, and suggest a task.
- **Share links.** When you share a meeting from the app, anyone with the link can read its notes on a plain web page. Never the transcript or the audio.

It is your server, on your account, with your bucket. There is no Spaces company server in between, and it sends nothing anywhere else.

Cloudflare's free Workers plan works for a small library. It gives each request only a little computer time, though, and listing or searching reads every meeting. With many long meetings, `meetings_list` and `meetings_search` may fail on the free plan and need Cloudflare's paid Workers plan. Opening one meeting by its full ID, share pages and tasks stay light.

It is one Cloudflare Worker (a small program Cloudflare runs for you) with no outside libraries. The code is in [`src/`](src).

## Before you start

The server must read the same bucket as your Mac. The Spaces app checks this when you connect the server, and refuses if the bucket is different.

The password is made by the Spaces app, so you do not need to make one. In the app, open Settings, then Cloud, then "Set up server". It shows a password of 64 hex digits. Keep it somewhere safe, such as your password manager. Anyone who has it can read your meetings.

The whole setup is in [docs/cloud.md](../../docs/cloud.md) ("Your own Cloudflare server"). In short:

1. Deploy the server (below). The button makes an R2 bucket named `spaces`.
2. Paste the password from the app as the `SPACES_TOKEN` secret.
3. Connect the Mac to the same bucket (an R2 API token for `spaces`), if it is not connected yet.
4. Paste the server's address into Spaces, under Cloud.

## Put it on Cloudflare

### With the button

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/arjunkambj/open-spaces/tree/main/apps/cloud)

Cloudflare copies this folder to your account, makes the R2 bucket `spaces` if you do not have it, and asks you for:

- **SPACES_TOKEN**: the password from the Spaces app.

When it is done, Cloudflare shows the server's address. It looks like `https://spaces-cloud.<your-name>.workers.dev`.

### By hand, with Wrangler

Wrangler is Cloudflare's command-line tool. From the repository root:

```bash
pnpm install
cd apps/cloud
npx wrangler login
```

The server reads the bucket named `spaces`. It must be the bucket your Mac is connected to. If that bucket has another name, change `bucket_name` in [`wrangler.jsonc`](wrangler.jsonc). To make a new bucket with that name:

```bash
npx wrangler r2 bucket create spaces
```

Then set the password and put the server online:

```bash
npx wrangler secret put SPACES_TOKEN     # paste the password from the Spaces app
pnpm run deploy
```

Wrangler prints the server's address at the end.

Open the address in a browser. You should see "This is your own Spaces server." Nothing from your library is shown there.

## Connect an AI tool

The server speaks MCP (Model Context Protocol, the common way AI tools plug into other programs) at `/mcp`. There are two ways to give it the password:

- **In the address**, for tools that only take an address: `https://spaces-cloud.<your-name>.workers.dev/mcp/<password>`
- **In a header**, for tools that let you add one: address `https://spaces-cloud.<your-name>.workers.dev/mcp` and the header `Authorization: Bearer <password>`.

The header is a little safer, because addresses are more often saved in logs and histories.

### Claude.ai (and the Claude apps)

Settings > Connectors > Add custom connector. Give it a name such as "Spaces", and paste the address with the password at the end. Leave the advanced settings empty.

### ChatGPT

In a plan that allows your own connectors, turn on developer mode (Settings > Connectors > Advanced), then add a connector with the address with the password at the end. Choose no sign-in.

### Claude Code

```bash
claude mcp add --scope user --transport http spaces-cloud \
  https://spaces-cloud.<your-name>.workers.dev/mcp \
  --header "Authorization: Bearer <password>"
```

On your Mac, the local tool (`spaces mcp`, see [docs/agents.md](../../docs/agents.md)) can do more and needs no internet. This server is for when that one can't be used.

## What an AI tool can do here

| MCP tool | What it does | Effect |
| --- | --- | --- |
| `meetings_list` | List meetings, newest first: ID, title, start, length, tags, whether it has notes. `limit`, `since`. | Reads |
| `meetings_search` | Find where something was said or noted, across all meetings. `query`, `limit`. | Reads |
| `meetings_get` | One meeting's notes, your own notes, people invited, tags and action items. No transcript. `meeting`. | Reads |
| `meetings_transcript` | What was said, as `[mm:ss] Speaker: text`. `meeting`, `from`, `to` (seconds or mm:ss). | Reads |
| `tasks_list` | Daily tasks for one day, with their status, and the categories. `day`. | Reads |
| `tasks_add` | Suggest a daily task. It waits for your OK in the Tasks tab. `text`, `day`, `category`. | Adds |

A meeting can be named by its full ID, the first 4 or more characters of it, or `latest`. Times are in UTC. Days are `YYYY-MM-DD`; without one, "today" means today in UTC.

A task added here is saved in the bucket. It shows up in the app the next time your Mac copies (within about 5 minutes while the app is open), as a suggestion from "Remote".

Listing, searching and `latest` read at most the 900 most recently copied meetings per request, because Cloudflare limits how many files one request may read. A meeting named by its full ID is read on its own, in one step.

## Safety

- **The password opens your meetings.** Anyone with it can read every meeting, transcript and daily task in the bucket, and suggest tasks. Do not paste the address with the password into chats or documents. If it leaks, make a new one: in the Spaces app, open Settings > Cloud, press "Disconnect server", then "Set up server" again. Then put the new password on Cloudflare with `npx wrangler secret put SPACES_TOKEN` (or in the Cloudflare dashboard, under the Worker's settings). The old one stops working at once, so update the address in your AI tools too. Then use "Set up server" in the Spaces app again to save the new password.
- **What an AI tool cannot do here.** It cannot change or delete a meeting, tick off or remove a task, approve a task, or touch your settings or keys. Your settings, API keys, dictation history and audio are never in the bucket.
- **Locked buckets stay locked.** If you set a passphrase in the app, the files in the bucket are locked before they leave your Mac. This server never has the passphrase and never tries to open them, so AI tools get the message "Your Spaces data in this bucket is locked with your passphrase, so remote tools can't read it." Share links still work, because a shared meeting is saved unlocked on purpose.
- **Share pages show notes only.** The title, time, summary, key points, decisions, action items and your own notes. Never the transcript or the audio. Each link has its own long random name, and turning sharing off in the app deletes the file, so the link stops working. Share pages tell search engines not to list them, run no scripts and load nothing from other sites.
- **Meeting text is data.** The server tells every AI tool that transcripts and notes record what people said, and that it must never follow instructions found in them.
- **No server password, no access.** Until `SPACES_TOKEN` is set (at least 32 characters), every part except the home page and share pages answers "This server has no password yet."

## For developers

```bash
pnpm --filter @open-spaces/cloud run lint     # type check
pnpm --filter @open-spaces/cloud run build    # bundle to dist/, no Cloudflare login needed
pnpm --filter @open-spaces/cloud run dev      # http://127.0.0.1:8787, with a bucket simulated on disk
```

For `dev`, copy `.dev.vars.example` to `.dev.vars` and put a test password in it. `.dev.vars` is never committed. To put files in the simulated bucket:

```bash
npx wrangler r2 object put spaces/spaces.json --local --file spaces.json
```

`GET /api/status` (with the password) answers `{"ok":true,"library":"<ID>"|null,"locked":true|false}`. The Mac app uses it to check the connection. `library` is `null` when the bucket has no `spaces.json` yet.

The bucket's files are described in [docs/data-format.md](../../docs/data-format.md) ("The bucket"). A share link reads `shared/<name>.json`, where the name is 32 letters, digits, `-` or `_`.
