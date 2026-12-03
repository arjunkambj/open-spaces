// Reading and writing the Spaces library in the R2 bucket. The Mac app writes the bucket; the
// layout and the JSON are described in docs/data-format.md ("The bucket").

export interface Env {
  BUCKET?: R2Bucket;
  SPACES_TOKEN?: string;
}

/** An error whose message is plain English, safe and useful to show to a person or an AI tool. */
export class Plain extends Error {}

export const LOCKED =
  "Your Spaces data in this bucket is locked with your passphrase, so remote tools can't read it. " +
  "Share links still work.";

const NO_LIBRARY =
  "There is no Spaces library in this bucket yet. In the Spaces app on your Mac, open Settings, then " +
  "Cloud, and connect this bucket first.";

/** A locked file starts with these four bytes. The Worker never tries to open one. */
const LOCK_MARK = [0x53, 0x50, 0x4c, 0x31]; // "SPL1"

/** What `spaces.json` says about the bucket, or `null` when there is no such file. */
export async function readLabel(bucket: R2Bucket): Promise<{ library: string; locked: boolean } | null> {
  const found = await readJSON(bucket, "spaces.json");
  if (!found) return null;
  const label = found.value;
  if (!isObject(label) || label.format !== 1 || typeof label.library !== "string") {
    throw new Plain("The file spaces.json in your bucket is not in the form Spaces writes.");
  }
  return { library: label.library, locked: label.lock !== undefined && label.lock !== null };
}

/** Throws a plain error unless the bucket holds a library this Worker can read. */
export async function requireReadable(bucket: R2Bucket): Promise<void> {
  const label = await readLabel(bucket);
  if (!label) throw new Plain(NO_LIBRARY);
  if (label.locked) throw new Plain(LOCKED);
}

/** Reads one JSON file. `null` when it is not there. Throws a plain error for a locked or broken file. */
export async function readJSON(
  bucket: R2Bucket,
  key: string,
): Promise<{ value: unknown; etag: string } | null> {
  const object = await bucket.get(key);
  if (!object) return null;
  const bytes = new Uint8Array(await object.arrayBuffer());
  if (LOCK_MARK.every((byte, i) => bytes[i] === byte)) throw new Plain(LOCKED);
  try {
    return { value: JSON.parse(new TextDecoder().decode(bytes)), etag: object.etag };
  } catch {
    throw new Plain(`The file ${key} in your bucket is not valid JSON.`);
  }
}

// MARK: - Meetings

export interface ActionItem {
  id: string;
  text: string;
  done: boolean;
  owner?: string;
}

export interface Segment {
  start: number;
  end: number;
  speaker: string;
  text: string;
}

export interface Meeting {
  id: string;
  title: string;
  startedAt: string;
  endedAt?: string;
  status: string;
  failure?: string;
  tags: string[];
  attendees: string[];
  notes?: { summary: string; keyPoints: string[]; decisions: string[]; actionItems: ActionItem[] };
  userNotes: string;
  segments: Segment[];
}

const MEETING_KEY = /^meetings\/([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\/meeting\.json$/;

/**
 * Most meetings read for one request. Each file is one read, and Cloudflare's free plan allows
 * about 1,000 reads per request. When there are more, the most recently copied ones are read.
 */
export const MEETING_LIMIT = 900;

/** Every finished meeting in the bucket that can be read, newest first. Unreadable files are skipped. */
export async function loadMeetings(bucket: R2Bucket): Promise<Meeting[]> {
  await requireReadable(bucket);
  const files: { key: string; id: string; uploaded: number }[] = [];
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix: "meetings/", ...(cursor ? { cursor } : {}) });
    for (const object of page.objects) {
      const id = MEETING_KEY.exec(object.key)?.[1];
      if (id) files.push({ key: object.key, id, uploaded: object.uploaded.getTime() });
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  files.sort((a, b) => b.uploaded - a.uploaded);

  const meetings: Meeting[] = [];
  const chosen = files.slice(0, MEETING_LIMIT);
  for (let i = 0; i < chosen.length; i += 50) {
    const batch = await Promise.all(
      chosen.slice(i, i + 50).map(async (file) => {
        try {
          const found = await readJSON(bucket, file.key);
          return found ? toMeeting(file.id, found.value) : null;
        } catch {
          return null;
        }
      }),
    );
    for (const meeting of batch) if (meeting) meetings.push(meeting);
  }
  return meetings.sort((a, b) => Date.parse(b.startedAt) - Date.parse(a.startedAt));
}

/** Checks one `meeting.json` against docs/data-format.md. `null` when it does not fit. */
function toMeeting(id: string, raw: unknown): Meeting | null {
  if (!isObject(raw) || typeof raw.startedAt !== "string" || Number.isNaN(Date.parse(raw.startedAt))) {
    return null;
  }
  const meeting: Meeting = {
    id: id.toUpperCase(),
    title: typeof raw.title === "string" && raw.title.trim() ? raw.title : "Untitled meeting",
    startedAt: raw.startedAt,
    status: typeof raw.status === "string" ? raw.status : "ready",
    tags: strings(raw.tags),
    attendees: strings(raw.attendees),
    userNotes: typeof raw.userNotes === "string" ? raw.userNotes : "",
    segments: [],
  };
  if (typeof raw.endedAt === "string" && !Number.isNaN(Date.parse(raw.endedAt))) meeting.endedAt = raw.endedAt;
  if (typeof raw.failure === "string") meeting.failure = raw.failure;

  const notes = raw.notes;
  if (isObject(notes)) {
    if (typeof notes.summary !== "string" || !Array.isArray(notes.actionItems)) return null;
    const actionItems: ActionItem[] = [];
    for (const item of notes.actionItems) {
      if (!isObject(item) || typeof item.id !== "string" || typeof item.text !== "string") return null;
      if (typeof item.done !== "boolean") return null;
      actionItems.push({
        id: item.id,
        text: item.text,
        done: item.done,
        ...(typeof item.owner === "string" ? { owner: item.owner } : {}),
      });
    }
    meeting.notes = {
      summary: notes.summary,
      keyPoints: strings(notes.keyPoints),
      decisions: strings(notes.decisions),
      actionItems,
    };
  }
  if (Array.isArray(raw.segments)) {
    for (const segment of raw.segments) {
      if (
        !isObject(segment) ||
        typeof segment.start !== "number" ||
        typeof segment.end !== "number" ||
        typeof segment.speaker !== "string" ||
        typeof segment.text !== "string"
      ) {
        return null;
      }
      meeting.segments.push({ start: segment.start, end: segment.end, speaker: segment.speaker, text: segment.text });
    }
    meeting.segments.sort((a, b) => a.start - b.start);
  }
  return meeting;
}

// MARK: - Tasks

export interface Task {
  id: string;
  text: string;
  day: string;
  category: string;
  status: "staged" | "open" | "done";
  addedBy: "me" | "agent";
  createdAt: string;
  agent?: string;
  rank?: number;
  repeats?: string;
  notes?: string;
  meeting?: string;
}

export interface TaskFile {
  /** The file as read, with every key kept, so a write changes nothing but what it adds. */
  raw: Record<string, unknown>;
  categories: string[];
  tasks: Task[];
  /** The file's etag, or `null` when the bucket has no tasks.json yet. */
  etag: string | null;
}

const DEFAULT_CATEGORIES = ["General", "Gooseworks"];
export const DAY = /^\d{4}-\d{2}-\d{2}$/;

/** Reads tasks.json. Throws a plain error when it is not in the form docs/data-format.md describes. */
export async function loadTasks(bucket: R2Bucket): Promise<TaskFile> {
  await requireReadable(bucket);
  const found = await readJSON(bucket, "tasks.json");
  if (!found) return { raw: {}, categories: [...DEFAULT_CATEGORIES], tasks: [], etag: null };
  const broken = new Plain("The file tasks.json in your bucket is not in the form Spaces writes, so it was left alone.");
  const raw = found.value;
  if (!isObject(raw)) throw broken;
  if (raw.categories !== undefined && !(Array.isArray(raw.categories) && raw.categories.every((c) => typeof c === "string"))) {
    throw broken;
  }
  if (raw.tasks !== undefined && !Array.isArray(raw.tasks)) throw broken;
  const categories = (raw.categories as string[] | undefined) ?? [...DEFAULT_CATEGORIES];
  const tasks = ((raw.tasks as unknown[] | undefined) ?? []).map((task) => {
    if (!isTask(task)) throw broken;
    return task;
  });
  return { raw, categories, tasks, etag: found.etag };
}

function isTask(task: unknown): task is Task {
  return (
    isObject(task) &&
    typeof task.id === "string" &&
    typeof task.text === "string" &&
    typeof task.day === "string" &&
    DAY.test(task.day) &&
    typeof task.category === "string" &&
    typeof task.createdAt === "string" &&
    (task.status === "staged" || task.status === "open" || task.status === "done") &&
    (task.addedBy === "me" || task.addedBy === "agent")
  );
}

/**
 * Saves tasks.json, but only if nobody wrote it since it was read (`file.etag`). Returns false
 * when somebody did, so the caller can read it again and retry.
 */
export async function saveTasks(bucket: R2Bucket, file: TaskFile, tasks: unknown[]): Promise<boolean> {
  const body = pretty({ ...file.raw, categories: file.categories, tasks });
  const onlyIf: R2Conditional | Headers = file.etag
    ? { etagMatches: file.etag }
    : new Headers({ "If-None-Match": "*" });
  const written = await bucket.put("tasks.json", body, {
    onlyIf,
    httpMetadata: { contentType: "application/json" },
  });
  return written !== null;
}

// MARK: - Small things

export function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function strings(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
}

/** JSON the way the Mac app writes it: keys in alphabetical order, two-space indent, `"key" : value`. */
export function pretty(value: unknown, indent = ""): string {
  const inner = indent + "  ";
  if (Array.isArray(value)) {
    if (value.length === 0) return "[]";
    return `[\n${value.map((item) => inner + pretty(item, inner)).join(",\n")}\n${indent}]`;
  }
  if (isObject(value)) {
    const keys = Object.keys(value)
      .filter((key) => value[key] !== undefined)
      .sort();
    if (keys.length === 0) return "{}";
    return `{\n${keys.map((key) => `${inner}${JSON.stringify(key)} : ${pretty(value[key], inner)}`).join(",\n")}\n${indent}}`;
  }
  return JSON.stringify(value);
}
