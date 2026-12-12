import "server-only";
import { cache } from "react";
import { and, asc, desc, eq, inArray } from "drizzle-orm";
import { db } from "@/db";
import { files, memberships, sets, teams, users } from "@/db/schema";
import { cleanChart, cleanText } from "@/lib/chart";
import type { StickyNote } from "@/lib/chart-notes";
import { teamCanReceive } from "@/lib/plans";
import { canSendSets, ownerSetting, teamSettings } from "@/lib/settings";
import { roleIn, senderOf, siteOrigin, TeamError } from "@/lib/teams";
import type { TeamRole } from "@/lib/account";

// Sets a leader sends to their team from the app (Send to band), and what the band pages read.
//
// The app sends the band copy of its .stageset file (SetBundle format 1) plus a `web` object with each song drawn
// in the set's key: see SentSet below. Only the fields listed here are kept, so anything about the leader's rig or
// church that slips into the band copy is dropped, and fields the site doesn't know are ignored.

/** One entry of the running order, as the band pages show it. */
export type BandItem =
  | {
      kind: "song";
      id: string;
      songID: string;
      title: string;
      artist: string | null;
      /** The key in this set, like "A" or "Bbm". */
      key: string | null;
      tempo: number | null;
      /** The chart with chords, by capo: [0] is no capo. Empty for a PDF-only song. */
      chords: string[];
      /** The chart as words only. */
      words: string | null;
      pdf: { sha256: string; size: number } | null;
      notes: StickyNote[];
      /** Practice tracks: the song's recording and labelled parts. Absent on sets sent before tracks existed. */
      tracks?: PracticeTrack[];
    }
  | { kind: "moment"; id: string; title: string; notes: string | null };

export type BandChart = { version: 1; items: BandItem[] };

/** One practice track. keyShift: semitones to shift it to play in the set's key (worked out by the app). */
export type PracticeTrack = {
  label: string;
  kind: "recording" | "part";
  sha256: string;
  size: number;
  type: string;
  durationSeconds: number | null;
  keyShift: number;
};

/** Audio the band page can play, by Content-Type, with the file ending it's stored under. */
export const audioTypes: Record<string, string> = {
  "audio/mp4": "m4a",
  "audio/x-m4a": "m4a",
  "audio/aac": "aac",
  "audio/mpeg": "mp3",
  "audio/wav": "wav",
  "audio/x-wav": "wav",
  "audio/wave": "wav",
  "audio/flac": "flac",
  "audio/x-flac": "flac",
};

function readTracks(v: unknown): PracticeTrack[] {
  const out: PracticeTrack[] = [];
  const seen = new Set<string>();
  for (const t of arr(v).slice(0, 24)) {
    const o = obj(t);
    if (!o || typeof o.sha256 !== "string" || !sha.test(o.sha256) || seen.has(o.sha256)) continue;
    const type = typeof o.type === "string" ? o.type.toLowerCase() : "";
    const size = int(o.size, 1, 1_000_000_000);
    if (!audioTypes[type] || !size) continue;
    seen.add(o.sha256);
    const kind = o.kind === "part" ? "part" : "recording";
    out.push({
      label: cleanText(o.label, 60) ?? (kind === "recording" ? "Recording" : "Part"),
      kind,
      sha256: o.sha256,
      size,
      type,
      durationSeconds: typeof o.durationSeconds === "number" && o.durationSeconds > 0 && o.durationSeconds < 36_000 ? Math.round(o.durationSeconds * 10) / 10 : null,
      keyShift: int(o.keyShift, -24, 24) ?? 0,
    });
  }
  // The recording first, then the parts in the order sent.
  return out.sort((a, b) => (a.kind === b.kind ? 0 : a.kind === "recording" ? -1 : 1));
}

export type SetSummary = {
  id: string;
  teamId: string;
  name: string;
  /** "2026-12-13", or null for a set without a date. */
  day: string | null;
  songCount: number;
  sentAt: string;
  url: string;
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const sha = /^[0-9a-f]{64}$/;
const dayRe = /^\d{4}-\d{2}-\d{2}$/;
const tints = new Set(["yellow", "pink", "blue", "green"]);

type Obj = Record<string, unknown>;
const obj = (v: unknown): Obj | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Obj) : null);
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const int = (v: unknown, lo: number, hi: number) => (typeof v === "number" && Number.isInteger(v) && v >= lo && v <= hi ? v : null);
const bad = (message: string) => new TeamError(400, message);

/**
 * "{title: Amazing Grace}" in the ChordPro text, for a song the app sent without a title. Looks only at short lines
 * near the top, with a pattern that can't backtrack, so a hostile song can't stall the server.
 */
function chordProTitle(text: unknown): string | null {
  if (typeof text !== "string") return null;
  for (const line of text.slice(0, 20_000).split("\n", 200)) {
    if (line.length > 300) continue;
    const m = /^\{[ \t]*(?:title|t)[ \t]*:([^}]{1,250})\}/i.exec(line.trim());
    if (m) return cleanText(m[1], 200);
  }
  return null;
}

/** All the chart HTML in one set may come to at most this much (about 40 songs drawn 9 ways). */
const maxChartBytes = 12_000_000;

function chartHTML(v: unknown, budget: { left: number }): string | null {
  if (typeof v !== "string" || !v.trim()) return null;
  if (v.length > 300_000) throw bad("One of the charts is too long to send. Try splitting the song.");
  budget.left -= v.length;
  if (budget.left < 0) throw new TeamError(413, "That set has too much in it to send in one go. Try sending fewer songs.");
  return cleanChart(v) || null;
}

/** Turns what the app sent into what's stored. Throws a 400 with a message the app shows as-is. */
export function readSentSet(setId: string, raw: Obj): { name: string; day: string | null; chart: BandChart; source: Obj } {
  if (raw.format !== 1) throw bad("This set file is from a newer version of the app. Update the website or the app.");
  const set = obj(raw.set);
  if (!set) throw bad("The set is missing from what was sent.");
  if (typeof set.id !== "string" || set.id.toLowerCase() !== setId.toLowerCase()) throw bad("The set's ID doesn't match the address it was sent to.");
  const web = obj(raw.web) ?? {};

  const name = cleanText(set.name, 200) ?? "Untitled set";
  let day: string | null = null;
  if (typeof web.day === "string" && dayRe.test(web.day)) day = web.day;
  else if (web.day === undefined && set.undated !== true && typeof set.date === "string" && dayRe.test(set.date.slice(0, 10))) day = set.date.slice(0, 10);

  const songs = new Map<string, Obj>();
  for (const s of arr(raw.songs).slice(0, 300)) {
    const o = obj(s);
    if (o && typeof o.fileName === "string") songs.set(o.fileName, o);
  }
  const drawn = new Map<string, Obj>();
  for (const w of arr(web.items).slice(0, 300)) {
    const o = obj(w);
    if (o && typeof o.id === "string") drawn.set(o.id.toLowerCase(), o);
  }

  const rawItems = arr(set.items);
  if (rawItems.length > 200) throw bad("A set can have at most 200 songs and moments.");
  const items: BandItem[] = [];
  const sourceItems: Obj[] = [];
  const seen = new Set<string>();
  const budget = { left: maxChartBytes };
  for (const it of rawItems) {
    const o = obj(it);
    if (!o || typeof o.id !== "string" || !uuid.test(o.id)) continue;
    const id = o.id.toLowerCase();
    if (seen.has(id)) continue; // a repeated item would only repeat its charts
    seen.add(id);
    const moment = obj(o.moment);
    if (moment) {
      items.push({ kind: "moment", id, title: cleanText(moment.title, 200) ?? "Moment", notes: cleanText(moment.notes, 4000) });
      sourceItems.push({ id, songID: "", moment: { title: cleanText(moment.title, 200), notes: cleanText(moment.notes, 4000) } });
      continue;
    }
    const songID = cleanText(o.songID, 500);
    if (!songID) continue;
    const song = songs.get(songID) ?? {};
    const w = drawn.get(id) ?? {};
    const pdf = obj(w.pdf);
    const notes: StickyNote[] = arr(song.notes)
      .slice(0, 50)
      .flatMap((n) => {
        const no = obj(n);
        const text = cleanText(no?.text, 1000);
        if (!no || !text) return [];
        const tint = (typeof no.tint === "string" && tints.has(no.tint) ? no.tint : "yellow") as StickyNote["tint"];
        return [{ section: int(no.section, 0, 9999), text, tint }];
      });
    items.push({
      kind: "song",
      id,
      songID,
      title: cleanText(w.title, 200) ?? chordProTitle(song.chordPro) ?? songID.replace(/\.[a-z0-9]+$/i, ""),
      artist: cleanText(w.artist, 200),
      key: cleanText(w.key, 12),
      tempo: int(w.tempo, 20, 400) ?? int(song.tempo, 20, 400),
      chords: arr(w.chords)
        .slice(0, 8)
        .map((h) => chartHTML(h, budget))
        .filter((h): h is string => Boolean(h)),
      words: chartHTML(w.words, budget),
      pdf: pdf && typeof pdf.sha256 === "string" && sha.test(pdf.sha256) && int(pdf.size, 1, 50_000_000) ? { sha256: pdf.sha256, size: pdf.size as number } : null,
      notes,
      ...(arr(w.tracks).length ? { tracks: readTracks(w.tracks) } : {}),
    });
    sourceItems.push({ id, songID, semitones: int(o.semitones, -11, 11), capo: int(o.capo, 0, 11) });
  }
  if (!items.some((i) => i.kind === "song")) throw bad("The set has no songs to send.");

  // Kept for the full web version: the songs' ChordPro text and practice keys. Nothing about rigs or Planning Center.
  const used = new Set(items.flatMap((i) => (i.kind === "song" ? [i.songID] : [])));
  const source: Obj = {
    format: 1,
    set: { id: setId.toLowerCase(), name, date: typeof set.date === "string" ? set.date : null, undated: set.undated === true, items: sourceItems },
    songs: [...songs.values()]
      .filter((s) => used.has(s.fileName as string))
      .map((s) => ({
        fileName: s.fileName,
        chordPro: typeof s.chordPro === "string" ? s.chordPro.slice(0, 200_000) : "",
        tempo: int(s.tempo, 20, 400),
        recordingKey: cleanText(s.recordingKey, 12),
        partShifts: partShifts(s.partShifts),
      })),
  };
  return { name, day, chart: { version: 1, items }, source };
}

const summary = (r: { teamId: string; id: string; name: string; day: string | null; songCount: number; sentAt: Date }): SetSummary => ({
  id: r.id,
  teamId: r.teamId,
  name: r.name,
  day: r.day,
  songCount: r.songCount,
  sentAt: r.sentAt.toISOString(),
  url: `${siteOrigin()}/band/${r.teamId}/${r.id}`,
});

const summaryColumns = { teamId: sets.teamId, id: sets.id, name: sets.name, day: sets.day, songCount: sets.songCount, sentAt: sets.sentAt };

/** Parts in another key than the recording: {label: semitones above it}, cleaned. Null when there are none. */
function partShifts(v: unknown): Record<string, number> | null {
  const o = obj(v);
  if (!o) return null;
  const out: Record<string, number> = {};
  for (const [label, n] of Object.entries(o).slice(0, 24)) {
    const clean = cleanText(label, 60);
    const shift = int(n, -24, 24);
    if (clean && shift !== null && shift !== 0) out[clean] = shift;
  }
  return Object.keys(out).length ? out : null;
}

/**
 * A sent set as the app imports it (like opening a .stageset): the set, and each song's ChordPro, tempo, practice
 * keys, sticky notes and PDF reference. Anyone on the team. The app fetches PDFs from the set's files route.
 */
export type BundleSong = {
  fileName: string;
  chordPro: string;
  tempo?: number;
  recordingKey?: string;
  partShifts?: Record<string, number>;
  notes?: { section?: number; text: string; tint: StickyNote["tint"] }[];
  pdf?: { sha256: string; size: number };
};

export async function setBundle(teamId: string, setId: string, userId: string): Promise<{ format: 1; sentAt: string; teamId: string; set: Obj; songs: BundleSong[] }> {
  const missing = new TeamError(404, "That set doesn't exist, or you're not on its team.");
  if (!uuid.test(setId)) throw missing;
  if (!(await roleIn(teamId, userId))) throw missing;
  const [row] = await (await db())
    .select({ chart: sets.chart, source: sets.source, sentAt: sets.sentAt })
    .from(sets)
    .where(and(eq(sets.teamId, teamId), eq(sets.id, setId.toLowerCase())));
  if (!row) throw missing;
  const source = row.source as { format: number; set: Obj; songs: Obj[] };
  const songItems = (row.chart as BandChart).items.filter((i): i is Extract<BandItem, { kind: "song" }> => i.kind === "song");
  const firstItem = (fileName: unknown) => songItems.find((i) => i.songID === fileName);
  return {
    format: 1,
    sentAt: row.sentAt.toISOString(),
    teamId,
    set: source.set,
    songs: source.songs.map((song): BundleSong => {
      const item = firstItem(song.fileName);
      const notes = (item?.notes ?? []).map((n) => ({ ...(n.section === null ? {} : { section: n.section }), text: n.text, tint: n.tint }));
      return {
        fileName: String(song.fileName),
        chordPro: typeof song.chordPro === "string" ? song.chordPro : "",
        ...(typeof song.tempo === "number" ? { tempo: song.tempo } : {}),
        ...(typeof song.recordingKey === "string" ? { recordingKey: song.recordingKey } : {}),
        ...(song.partShifts ? { partShifts: song.partShifts as Record<string, number> } : {}),
        ...(notes.length ? { notes } : {}),
        ...(item?.pdf ? { pdf: item.pdf } : {}),
      };
    }),
  };
}

/** Checks the person may send sets to this team right now, before anything is read or stored. */
export async function mayPutSet(teamId: string, userId: string) {
  await senderOf(teamId, userId);
  if (!(await ownerSetting("sendingSets")))
    throw new TeamError(503, "Sending sets to the band is paused for a little while. Your set is safe in the app; send it again later.");
  // Never locked out: sets already sent stay readable, and the app keeps working. Only sending new ones pauses.
  if (!(await teamCanReceive(teamId)))
    throw new TeamError(402, "Sending new sets needs a Leader plan on this team. The sets already sent stay on the band's page.");
}

/** Send to band: stores the set for the team, replacing an earlier send of the same set. Leaders, and production if the team allows. */
export async function putSet(teamId: string, setId: string, userId: string, raw: Obj): Promise<SetSummary> {
  if (!uuid.test(setId)) throw new TeamError(404, "That set address isn't right.");
  await mayPutSet(teamId, userId);
  const { name, day, chart, source } = readSentSet(setId, raw);
  const songCount = chart.items.filter((i) => i.kind === "song").length;
  const id = setId.toLowerCase();
  const d = await db();
  const values = { name, day, songCount, chart, source, sentBy: userId, sentAt: new Date() };
  await d
    .insert(sets)
    .values({ teamId, id, ...values })
    .onConflictDoUpdate({ target: [sets.teamId, sets.id], set: values });
  const [row] = await d.select(summaryColumns).from(sets).where(and(eq(sets.teamId, teamId), eq(sets.id, id)));
  return summary(row);
}

/** Takes a set off the band's pages. Whoever can send sets to the team can remove them. */
export async function deleteSet(teamId: string, setId: string, userId: string) {
  await senderOf(teamId, userId);
  if (!uuid.test(setId)) return;
  await (await db()).delete(sets).where(and(eq(sets.teamId, teamId), eq(sets.id, setId.toLowerCase())));
}

/** A team's sets, newest service day first. Anyone on the team. */
export async function teamSets(teamId: string, userId: string): Promise<SetSummary[]> {
  if (!(await roleIn(teamId, userId))) throw new TeamError(404, "That team doesn't exist, or you're not on it.");
  const rows = await (await db()).select(summaryColumns).from(sets).where(eq(sets.teamId, teamId)).orderBy(desc(sets.day), desc(sets.sentAt));
  return rows.map(summary);
}

/** Every set from every team the person is on, with the team's name. Sorted by the band page. */
export async function bandSets(userId: string): Promise<(SetSummary & { teamName: string })[]> {
  const d = await db();
  const mine = d.select({ teamId: memberships.teamId }).from(memberships).where(eq(memberships.userId, userId));
  const rows = await d
    .select({ ...summaryColumns, teamName: teams.name })
    .from(sets)
    .innerJoin(teams, eq(teams.id, sets.teamId))
    .where(inArray(sets.teamId, mine))
    .orderBy(asc(sets.day), desc(sets.sentAt));
  return rows.map((r) => ({ ...summary(r), teamName: r.teamName }));
}

export type BandSet = SetSummary & { teamName: string; role: TeamRole; canSend: boolean; sentBy: string | null; items: BandItem[] };

/** One set for the band pages. Anyone on the team; everyone else gets a 404, so set addresses reveal nothing. */
export async function bandSet(teamId: string, setId: string, userId: string): Promise<BandSet> {
  const missing = new TeamError(404, "That set doesn't exist, or you're not on its team.");
  if (!uuid.test(setId)) throw missing;
  const role = await roleIn(teamId, userId);
  if (!role) throw missing;
  const d = await db();
  const [row] = await d
    .select({ ...summaryColumns, chart: sets.chart, teamName: teams.name, teamSettings: teams.settings, sentBy: users.name })
    .from(sets)
    .innerJoin(teams, eq(teams.id, sets.teamId))
    .leftJoin(users, eq(users.id, sets.sentBy))
    .where(and(eq(sets.teamId, teamId), eq(sets.id, setId.toLowerCase())));
  if (!row) throw missing;
  const canSend = canSendSets(role, await teamSettings(row.teamSettings));
  return { ...summary(row), teamName: row.teamName, role, canSend, sentBy: row.sentBy, items: (row.chart as BandChart).items };
}

/** Whether the set lists this PDF, so it can be served to the set's team. */
export async function setHasFile(teamId: string, setId: string, userId: string, sha256: string): Promise<boolean> {
  const s = await bandSet(teamId, setId, userId);
  return s.items.some((i) => i.kind === "song" && (i.pdf?.sha256 === sha256 || i.tracks?.some((t) => t.sha256 === sha256)));
}

/** Which of these PDFs the site doesn't have yet, so the app uploads only those. */
export async function missingFiles(hashes: string[]): Promise<string[]> {
  const want = [...new Set(hashes.filter((h) => sha.test(h)))].slice(0, 500);
  if (!want.length) return [];
  const have = await (await db()).select({ sha256: files.sha256 }).from(files).where(inArray(files.sha256, want));
  const got = new Set(have.map((h) => h.sha256));
  return want.filter((h) => !got.has(h));
}

/** bandSet, read once per request however many times a page (and its title) asks for it. */
export const bandSetOnce = cache(bandSet);
