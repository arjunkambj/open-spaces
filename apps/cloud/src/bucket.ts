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

/** A meeting's file, spelled exactly as the Mac writes it (an upper-case UUID). */
const MEETING_KEY = /^meetings\/([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\/meeting\.json$/;
const UUID = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;

/**
 * Most meetings read for one request. Each file is one read, and Cloudflare's free plan allows
 * about 1,000 reads per request. When there are more, the most recently copied ones are read.
 */
export const MEETING_LIMIT = 900;

interface MeetingFile {
  key: string;
  id: string;
  uploaded: number;
}

/** The meeting files in the bucket, most recently copied first. Lists names only; reads no file. */
async function meetingFiles(bucket: R2Bucket): Promise<MeetingFile[]> {
  const files: MeetingFile[] = [];
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix: "meetings/", ...(cursor ? { cursor } : {}) });
    for (const object of page.objects) {
      const id = MEETING_KEY.exec(object.key)?.[1];
      if (id) files.push({ key: object.key, id, uploaded: object.uploaded.getTime() });
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return files.sort((a, b) => b.uploaded - a.uploaded);
}

/** Every finished meeting in the bucket that can be read, newest first. Unreadable files are skipped. */
export async function loadMeetings(bucket: R2Bucket): Promise<Meeting[]> {
  await requireReadable(bucket);
  const meetings: Meeting[] = [];
  const chosen = (await meetingFiles(bucket)).slice(0, MEETING_LIMIT);
  for (let i = 0; i < chosen.length; i += 50) {
    const batch = await Promise.all(chosen.slice(i, i + 50).map((file) => readMeeting(bucket, file.id)));
    for (const meeting of batch) if (meeting) meetings.push(meeting);
  }
  return meetings.sort((a, b) => Date.parse(b.startedAt) - Date.parse(a.startedAt));
}

/**
 * Finds one meeting by its full ID (one read), the first 4 or more characters of its ID (a
 * listing, then one read), or "latest" (reads them all). Throws a plain error when there is none.
 */
export async function findMeeting(bucket: R2Bucket, wanted: string): Promise<Meeting> {
  const key = wanted.trim().toUpperCase();
  if (key === "LATEST") {
    const meetings = await loadMeetings(bucket);
    if (meetings.length === 0) throw new Plain("There are no meetings in your bucket yet.");
    return meetings[0]!;
  }
  await requireReadable(bucket);
  let id = key;
  if (!UUID.test(key)) {
    if (key.length < 4) throw new Plain('Give at least the first 4 characters of the meeting\'s ID, or "latest".');
    const found = (await meetingFiles(bucket)).filter((file) => file.id.startsWith(key));
    if (found.length === 0) throw new Plain(`No meeting has an ID that starts with "${key.slice(0, 40)}".`);
    if (found.length > 1) throw new Plain(`${found.length} meetings have an ID that starts with "${key}". Give more of the ID.`);
    id = found[0]!.id;
  }
  const meeting = await readMeeting(bucket, id);
  if (meeting === undefined) throw new Plain(`No meeting has the ID ${id}.`);
  if (meeting === null) throw new Plain(`The meeting ${id} in your bucket could not be read.`);
  return meeting;
}

/** One meeting. `undefined` when there is no such file, `null` when it cannot be read. */
async function readMeeting(bucket: R2Bucket, id: string): Promise<Meeting | null | undefined> {
  try {
    const found = await readJSON(bucket, `meetings/${id}/meeting.json`);
    return found ? toMeeting(id, found.value) : undefined;
  } catch {
    return null;
  }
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

// The rules below copy the Mac's (packages/domain/Sources/SpacesDomain/Tasks.swift). A file the
// Mac cannot read would hide every task, so the Worker writes nothing that breaks one of them.

const DEFAULT_CATEGORIES = ["General", "Gooseworks"];
/** The most tasks the list holds, and the most characters in a task's text (`TaskList`). */
export const MOST_TASKS = 5_000;
export const TEXT_LIMIT = 500;
const DAY_FORM = /^(\d{4})-(\d{2})-(\d{2})$/;
const MOMENT = /^(\d{4})-(\d{2})-(\d{2})(?:[Tt ]([01]\d|2[0-3]):[0-5]\d(?::(?:[0-5]\d|60)(?:[.,]\d+)?)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):?(?:[0-5]\d)?)?)?$/;

/**
 * A day written `yyyy-MM-dd` that the Mac reads as a day. Years 1583 to 9999 only: the Mac's
 * calendar skips 10 days of October 1582 and counts years before 1 differently.
 */
export function isTaskDay(text: string): boolean {
  const parts = DAY_FORM.exec(text);
  if (!parts) return false;
  const [year, month, day] = [Number(parts[1]), Number(parts[2]), Number(parts[3])];
  if (year < 1583) return false;
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
}

/**
 * One line, as the Mac makes it: control characters, line and paragraph breaks, and the
 * invisible marks that turn text direction around become spaces; runs of white space become
 * one space; the ends are trimmed.
 */
export function oneLine(text: string): string {
  return text
    .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g, " ")
    .split(/[\t\n\v\f\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/)
    .filter(Boolean)
    .join(" ");
}

/** Characters as a person counts them (and as the Mac counts them for its limits). */
export function characters(text: string): number {
  let count = 0;
  for (const _ of new Intl.Segmenter("en", { granularity: "grapheme" }).segment(text)) count++;
  return count;
}

/** Text that holds half of a character pair (a lone surrogate). The Mac cannot read such JSON. */
export function hasBrokenCharacter(text: string): boolean {
  return /[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/.test(text);
}

/** Reads tasks.json. Throws a plain error when it is not in the form docs/data-format.md describes. */
export async function loadTasks(bucket: R2Bucket): Promise<TaskFile> {
  await requireReadable(bucket);
  const found = await readJSON(bucket, "tasks.json");
  if (!found) return { raw: {}, categories: [...DEFAULT_CATEGORIES], tasks: [], etag: null };
  const raw = found.value;
  if (!isTaskFile(raw)) {
    throw new Plain("The file tasks.json in your bucket is not in the form Spaces writes, so it was left alone.");
  }
  const categories = (raw.categories as string[] | undefined) ?? [...DEFAULT_CATEGORIES];
  return { raw, categories, tasks: (raw.tasks as Task[] | undefined) ?? [], etag: found.etag };
}

/** Whether the Mac can read `raw` as its task list. */
function isTaskFile(raw: unknown): raw is Record<string, unknown> {
  if (!isObject(raw) || !wellFormed(raw)) return false;
  const categories = raw.categories;
  if (categories !== undefined) {
    if (!Array.isArray(categories) || categories.length === 0) return false;
    if (!categories.every((name) => typeof name === "string")) return false;
  }
  const names = (categories as string[] | undefined) ?? DEFAULT_CATEGORIES;
  if (raw.tasks === undefined) return true;
  return Array.isArray(raw.tasks) && raw.tasks.every((task) => isTask(task, names));
}

/** Whether the Mac can read `task` (Swift's `DailyTask`), in a list with these categories. */
function isTask(task: unknown, categories: string[]): task is Task {
  if (!isObject(task)) return false;
  const optional = (key: string, check: (value: unknown) => boolean) =>
    task[key] === undefined || task[key] === null || check(task[key]);
  const isUUID = (value: unknown) => typeof value === "string" && UUID.test(value);
  return (
    isUUID(task.id) &&
    typeof task.text === "string" &&
    typeof task.day === "string" &&
    isTaskDay(task.day) &&
    typeof task.category === "string" &&
    categories.includes(task.category) &&
    typeof task.createdAt === "string" &&
    isMoment(task.createdAt) &&
    (task.status === "staged" || task.status === "open" || task.status === "done") &&
    (task.addedBy === "me" || task.addedBy === "agent") &&
    optional("agent", (value) => typeof value === "string") &&
    optional("rank", (value) => Number.isSafeInteger(value)) &&
    optional("repeats", (value) => value === "daily" || value === "weekdays" || value === "weekly") &&
    optional("repeatedAs", isUUID) &&
    optional("notes", (value) => typeof value === "string") &&
    optional("meeting", isUUID)
  );
}

/** A date or date-time in the forms the Mac reads (docs/data-format.md). */
function isMoment(text: string): boolean {
  const parts = MOMENT.exec(text);
  if (!parts) return false;
  const [year, month, day] = [Number(parts[1]), Number(parts[2]), Number(parts[3])];
  const date = new Date(Date.UTC(2000, month - 1, day));
  date.setUTCFullYear(year);
  return date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
}

/** No string anywhere in `value`, keys included, holds a lone surrogate. */
function wellFormed(value: unknown): boolean {
  if (typeof value === "string") return !hasBrokenCharacter(value);
  if (Array.isArray(value)) return value.every(wellFormed);
  if (isObject(value)) return Object.entries(value).every(([key, item]) => !hasBrokenCharacter(key) && wellFormed(item));
  return true;
}

/**
 * Saves tasks.json, but only if nobody wrote it since it was read (`file.etag`). Returns false
 * when somebody did, so the caller can read it again and retry. Throws a plain error, and
 * writes nothing, when the new list breaks one of the Mac's rules.
 */
export async function saveTasks(bucket: R2Bucket, file: TaskFile, tasks: unknown[]): Promise<boolean> {
  const content = { ...file.raw, categories: file.categories, tasks };
  if (tasks.length > MOST_TASKS || !isTaskFile(content)) {
    throw new Plain("The task could not be added: the task list would no longer be one Spaces can read.");
  }
  const body = pretty(content);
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
