# Use Spaces on more than one Mac

Spaces can keep a copy of your library in online storage that you own. Every Mac you connect to the same storage shares one library. Add a dictionary word on one Mac and the other Macs get it.

This is off by default. You turn it on in Settings, under Cloud.

## What you need to know first

- **This Mac's data folder stays the main copy.** The cloud is a copy, not the real thing. Spaces works the same with no connection to it.
- **The storage is yours.** It is an S3-compatible bucket. A bucket is a folder in online storage, and "S3-compatible" means it speaks the same language as Amazon S3. Cloudflare R2, Amazon S3, Backblaze B2 and many others work.
- **There is still no Spaces server, no account, no analytics.** The app talks to the storage address you give it, and only after you connect one.

## What is copied

- Dictionary words (`dictionary.json`)
- Snippets (`snippets.json`)
- Daily tasks (`tasks.json`)
- Finished meetings, with their transcript and notes (`meetings/<ID>/meeting.json`)

A meeting that is still recording or processing is copied once it is finished. A meeting whose transcript failed, in full or in part, stays on the Mac that recorded it until you try it again there and it works: only that Mac has its audio. A meeting whose notes failed, or whose last part was lost when the app closed, is copied as it is.

## What is never copied

- Your settings
- Your API keys (`api-key.json`)
- Your dictation history
- Any audio, from dictations or meetings
- The `agents` folder

Each Mac keeps its own settings and its own keys.

## When it runs

Spaces copies:

- right after the app starts,
- about 10 seconds after something changes,
- every 5 minutes,
- when you press "Sync now" in Settings, under Cloud.

## Set up with Cloudflare R2 (recommended)

R2 gives you 10 GB free, and there is no fee for downloading your own data.

1. In the Cloudflare dashboard, open R2 and create a bucket. Pick any name, for example `my-spaces`.
2. Create an R2 API token. Give it "Object Read & Write" on that bucket only.
3. The token page shows three things. Copy them now, because the secret is shown only once:
   - the Access Key ID,
   - the Secret Access Key,
   - the S3 address (it looks like `https://<account-id>.r2.cloudflarestorage.com`).
4. In Spaces, open Settings, then Cloud, then "Connect storage".
5. Fill in the form:
   - **Storage address:** the S3 address from step 3.
   - **Bucket name:** the name from step 1.
   - **Region:** `auto`
   - **Access key ID** and **Secret access key:** from step 3.
   - **Passphrase:** optional. See "Lock it with a passphrase" below.
6. Press Connect. Spaces makes its first copy.

To add another Mac, install Spaces there and enter the same details. If you used a passphrase, enter the same one.

## Set up with Amazon S3

1. Create a bucket.
2. Create an IAM user (a login made only for this job). Give it a policy limited to that bucket, with these four permissions: `s3:ListBucket`, `s3:GetObject`, `s3:PutObject` and `s3:DeleteObject`.
3. Make an access key for that user.
4. In Spaces, use an address like `https://s3.us-east-1.amazonaws.com`, your bucket name, and the bucket's region (for example `us-east-1`). The address and the region must match.

## Set up with Backblaze B2

1. Create a bucket.
2. Create an application key limited to that bucket.
3. The bucket page shows its S3 address. It looks like `https://s3.us-west-004.backblazeb2.com`.
4. In Spaces, use that address, the bucket name, the key ID as the Access key ID, the application key as the Secret access key, and the region from the address (here `us-west-004`).

## Other storage

Any S3-compatible service should work. Enter its address, bucket name, region and keys. The address must start with `https://`. Plain `http://` is allowed only for `localhost`. Enter the address without the bucket's name on the end: some services show it that way.

## Lock it with a passphrase

A passphrase is optional. Without one, the files in the bucket are readable by anyone who can open the bucket, including the storage company.

With a passphrase, Spaces locks every file on your Mac before it sends it. The storage company can't read it. Spaces uses AES-256-GCM, a strong, widely used lock. The key for it is made from your passphrase (with PBKDF2-SHA256, 600,000 rounds, and a random salt).

- Every other Mac needs the same passphrase.
- **If you lose the passphrase, the copy in the cloud can't be read, and Spaces can't get it back.** Your data on your Macs is not affected. Keep the passphrase somewhere safe, such as a password manager.
- A bucket set up without a passphrase stays without one. To change that, connect to a new bucket.
- File names are not hidden. Meeting IDs are visible in the bucket.

## How merging works

Say two Macs changed the same thing between two rounds of copying. Spaces keeps both changes where they touch different parts. For example:

- Two different tasks, one added on each Mac: both stay.
- A title changed on one Mac and a tag added on the other: you get both.

Where both Macs changed the same part, the Mac doing the copy keeps its own change.

Deleting works like this. If you delete something on one Mac, it is deleted everywhere. The one exception: if another Mac changed that item since the last copy, it stays.

## Disconnect

In Settings, under Cloud, press Disconnect. This Mac forgets the bucket, its keys and the passphrase. Nothing is deleted: the bucket keeps its files, and this Mac keeps its data.

## If it says the bucket changed

Each bucket has a small file, `spaces.json`, with a random library ID. Every Mac connected to it remembers that ID. If the bucket is wiped, or swapped for another one, the ID is gone or different. Spaces then stops and asks you to connect again.

If another Mac runs a newer Spaces that stores something this one doesn't know yet, sync stops on this Mac and asks you to update. Nothing is copied until you do, so the newer Mac's data is never cut short.

Spaces never takes an empty bucket to mean "everything was deleted". Nothing on your Mac is removed.

To go on, press Disconnect in Settings, under Cloud, then connect again. Check first that you are using the bucket you meant to.

## If something goes wrong

- **"Access denied" or a wrong key message.** Check the Access key ID and Secret access key. Check that the key may read and write this bucket.
- **Bucket not found.** Check the bucket name, the storage address and the region. For Cloudflare R2 the region is `auto`.
- **Wrong passphrase.** Enter the one used on the first Mac. Spaces can check it, because the bucket holds a small proof of it.
- **No internet.** Nothing is lost. Spaces tries again at the next round, and you can press "Sync now" once you are back online.
- **The address is refused.** It must start with `https://`.

The files the app keeps for syncing are described in [data-format.md](data-format.md).

## Your own Cloudflare server (optional)

This part needs a Cloudflare R2 bucket. It is a second, separate switch. You can use sync without it.

You can put a small server on your own Cloudflare account. It is a Cloudflare Worker, which is a small program that Cloudflare runs for you. It reads the same bucket your Mac copies to. Spaces still runs no server of its own. This one is yours, on your account. Cloudflare's free plan is enough for share links and a small library. With many long meetings, AI tools that list or search them may need Cloudflare's paid Workers plan, because the server reads every meeting to answer.

It adds two things:

- **Share links.** Share a finished meeting and anyone with the link can read its notes on a plain web page.
- **AI tools while your Mac is off.** Claude.ai, ChatGPT or Claude Code can read your meetings and daily tasks from the server.

### Set it up

The Deploy to Cloudflare button makes a new R2 bucket named `spaces`. So the simplest order is to deploy the server first, then connect the Mac to that bucket.

1. Open the [Deploy to Cloudflare button](https://deploy.workers.cloudflare.com/?url=https://github.com/arjunkambj/open-spaces/tree/main/apps/cloud). It copies the server to your account and makes the `spaces` bucket.
2. In Spaces, open Settings, then Cloud, then "Set up server". Spaces makes a password for the server: 64 hex digits (the numbers 0 to 9 and the letters a to f). Copy it.
3. Back in Cloudflare, paste the password as the `SPACES_TOKEN` secret, then deploy. Cloudflare shows the server's address. It looks like `https://<name>.workers.dev`.
4. If you have not yet connected the Mac to the bucket, do it now. Make an R2 API token for the `spaces` bucket and connect (see "Set up with Cloudflare R2" above). Use the same bucket as the server.
5. Paste the server's address into Spaces, under Cloud.

Spaces then checks the server. It must answer to your password, and it must read the same bucket as this Mac (the same library ID, see "If it says the bucket changed"). If either is wrong, Spaces says so and saves nothing.

Once it checks out, Spaces saves the address in `settings.json` and the password in `api-key.json`, under the server's host. The password is sent only to that server.

To deploy by hand, or to use a bucket with another name, see [apps/cloud/README.md](../apps/cloud/README.md).

### Share a meeting

On a finished meeting, press Share. Spaces publishes a read-only page at `<server>/s/<token>`. The token is a long random name, so the link can't be guessed.

- **The page shows:** the title, the date, the AI notes, the action items and your own notes.
- **It never shows:** the transcript or the audio.
- **Share again** to update the page. The address stays the same.
- **Stop sharing** deletes the page, and the link stops working.

The page is saved in the bucket as `shared/<token>.json`, in plain JSON. This is true even if you locked the bucket with a passphrase. You chose to share that meeting, and the server has no passphrase to open locked files. Everything else in a locked bucket stays locked.

The meeting remembers that it is shared, so your other Macs know too. Each time Spaces copies, it deletes shared pages that no meeting points to any more, for example when you deleted the meeting on another Mac. It leaves a page alone for the first hour after it was made.

### Connect an AI tool

The server speaks MCP (the common way AI tools plug into other programs) at `/mcp`. Give it the password in one of two ways:

- **In the address**, for tools that take only an address, such as a custom connector in Claude.ai: `<server>/mcp/<password>`
- **In a header**, for tools that let you add one: address `<server>/mcp` and the header `Authorization: Bearer <password>`.

The header is a little safer, because addresses end up in logs and histories more often. [apps/cloud/README.md](../apps/cloud/README.md) has the steps for each tool and the list of what a tool can do.

### Keep it safe

- **The password opens your meetings.** Anyone with the server address and the password can read every meeting, transcript and daily task in the bucket. Treat the address with the password in it like a password. Don't paste it into chats or documents.
- **If it leaks,** press "Disconnect server" in Spaces, then "Set up server" to make a new password. Paste it as the `SPACES_TOKEN` secret in Cloudflare (in its dashboard, or with `wrangler secret put SPACES_TOKEN`), then enter the server's address in Spaces again. The old password stops working as soon as the secret changes.
- **A locked bucket can't be read remotely.** AI tools get a message that the data is locked. Share links still work.
- **A share link is public.** Anyone who has it can read that page. Stop sharing to close it.
- **An AI tool can't change your library.** It can read meetings and tasks and suggest a task. A suggested task waits for your OK.

### Disconnect the server

In Settings, under Cloud, press "Disconnect server". This Mac forgets the server's address and password. Nothing is deleted. Pages you shared keep working until you stop sharing them, because the server and the bucket are still there.
