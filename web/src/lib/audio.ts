import "server-only";
import { createHash, randomUUID } from "node:crypto";
import { and, eq, gt, inArray, sum } from "drizzle-orm";
import { del, get, head, issueSignedToken, parseStoreIdFromDelegationToken, presignUrl, rename } from "@vercel/blob";
import { db } from "@/db";
import { files, memberships, teams } from "@/db/schema";
import { filesConfigured } from "@/lib/files";
import { teamCanReceive } from "@/lib/plans";
import { audioTypes } from "@/lib/sets";
import { canSendSets, teamSettings } from "@/lib/settings";
import { TeamError } from "@/lib/teams";

// Practice tracks in private Vercel Blob storage, named by their SHA-256 like PDFs. Audio is too big to pass through
// a function (about 4.5 MB a request), so the app uploads straight to storage:
//   1. POST /api/v1/files/{sha}/upload {size, type}: the site checks the sender and answers with a one-time address
//      in a holding area ("incoming/…"), good for two hours, that accepts exactly that size and type.
//   2. The app PUTs the file there, with the headers given.
//   3. POST /api/v1/files/{sha}/done {uploadId}: the site reads the file back, checks its SHA-256, and only then
//      files it under audio/{sha}. So no one can put other audio under a hash another team's set uses.
// The band hears tracks through short-lived signed addresses, made only for people on a team whose set lists them.

/** The largest track the site takes. A long medley as WAV can pass 150 MB; the app converts WAV to AAC first. */
export const maxTrackBytes = 300_000_000;
const uploadHours = 2;
/** What one person can add in a day: about 25 songs' recordings and parts as AAC, or a few long WAVs. */
export const dailyUploadBytes = 3_000_000_000;
const listenHours = 6;

export const audioPath = (sha256: string, type: string) => `audio/${sha256}.${audioTypes[type] ?? "audio"}`;
const incomingPath = (userId: string, sha256: string, uploadId: string) =>
  `incoming/${createHash("sha256").update(userId).digest("hex").slice(0, 16)}/${sha256}-${uploadId}`;

/** Whether the person can send sets to a team that can receive them (it has a plan). */
async function senderAnywhere(userId: string) {
  const mine = await (await db())
    .select({ teamId: teams.id, role: memberships.role, settings: teams.settings })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(eq(memberships.userId, userId));
  for (const m of mine) if (canSendSets(m.role, await teamSettings(m.settings)) && (await teamCanReceive(m.teamId))) return true;
  return false;
}

/** Bytes of tracks the person added in the last day. */
async function addedToday(userId: string): Promise<number> {
  const [r] = await (await db())
    .select({ n: sum(files.size) })
    .from(files)
    .where(and(eq(files.uploadedBy, userId), gt(files.createdAt, new Date(Date.now() - 86_400_000))));
  return Number(r?.n ?? 0);
}

export type UploadPlan =
  | { stored: true }
  | {
      stored: false;
      uploadId: string;
      /** PUT the file's bytes here, with exactly these headers. */
      method: "PUT";
      url: string;
      headers: Record<string, string>;
      expiresAt: string;
    };

/** Step 1: where to upload a track, or {stored: true} when the website already has it. */
export async function planUpload(userId: string, sha256: string, size: number, type: string): Promise<UploadPlan> {
  if (!filesConfigured()) throw new TeamError(503, "Track storage isn't set up on the website yet. The set still sends without tracks.");
  if (!(await senderAnywhere(userId))) throw new TeamError(403, "Only people who can send sets to a team can send practice tracks.");
  type = type.toLowerCase();
  if (!audioTypes[type]) throw new TeamError(415, "Send tracks as M4A (AAC), MP3, WAV or FLAC.");
  if (!Number.isInteger(size) || size < 1) throw new TeamError(400, "Say the track's size in bytes.");
  if (size > maxTrackBytes) throw new TeamError(413, "That track is over 300 MB. Convert it to AAC (.m4a) and send it again.");
  const [have] = await (await db()).select({ sha256: files.sha256 }).from(files).where(eq(files.sha256, sha256));
  if (have) return { stored: true };
  if ((await addedToday(userId)) + size > dailyUploadBytes)
    throw new TeamError(429, "That's a lot of practice tracks for one day. Send the rest tomorrow; the set still sends without them.");

  const uploadId = randomUUID();
  const pathname = incomingPath(userId, sha256, uploadId);
  const validUntil = Date.now() + uploadHours * 3_600_000;
  const token = await issueSignedToken({ pathname, operations: ["put"], validUntil, maximumSizeInBytes: size, allowedContentTypes: [type] });
  const { presignedUrl } = await presignUrl(token, {
    operation: "put",
    access: "private",
    pathname,
    validUntil,
    maximumSizeInBytes: size,
    allowedContentTypes: [type],
    addRandomSuffix: false,
    allowOverwrite: false,
  });
  return {
    stored: false,
    uploadId,
    method: "PUT",
    url: presignedUrl,
    headers: {
      "content-type": type,
      "x-content-type": type,
      "x-vercel-blob-access": "private",
      "x-vercel-blob-store-id": parseStoreIdFromDelegationToken(token.delegationToken),
      "x-api-version": "13",
    },
    expiresAt: new Date(validUntil).toISOString(),
  };
}

/** Step 3: checks the uploaded file and files it under its hash. */
export async function finishUpload(userId: string, sha256: string, uploadId: string): Promise<{ stored: boolean }> {
  if (!filesConfigured()) throw new TeamError(503, "Track storage isn't set up on the website yet.");
  if (!/^[0-9a-f-]{36}$/.test(uploadId)) throw new TeamError(400, "Send the uploadId the upload step gave you.");
  const d = await db();
  const [have] = await d.select({ sha256: files.sha256 }).from(files).where(eq(files.sha256, sha256));
  const pathname = incomingPath(userId, sha256, uploadId);
  if (have) {
    await del(pathname).catch(() => {});
    return { stored: false };
  }
  const r = await get(pathname, { access: "private", useCache: false }).catch(() => null);
  if (!r || r.statusCode !== 200) throw new TeamError(404, "The track hasn't arrived. Upload it again, then try this again.");
  const type = (r.blob.contentType ?? "").toLowerCase();
  const hash = createHash("sha256");
  let size = 0;
  const reader = r.stream.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    hash.update(value);
    size += value.length;
  }
  if (hash.digest("hex") !== sha256 || !audioTypes[type]) {
    await del(pathname).catch(() => {});
    throw new TeamError(400, "The track didn't arrive whole. Send it again.");
  }
  await rename(pathname, audioPath(sha256, type), { access: "private", contentType: type, addRandomSuffix: false, allowOverwrite: true });
  await d.insert(files).values({ sha256, size, type, uploadedBy: userId }).onConflictDoNothing();
  return { stored: true };
}

/** What's stored for these hashes: type and size, for the tracks that reached the website. */
export async function storedTracks(sha256s: string[]): Promise<Map<string, { type: string; size: number }>> {
  const out = new Map<string, { type: string; size: number }>();
  if (!filesConfigured() || !sha256s.length) return out;
  const rows = await (await db())
    .select({ sha256: files.sha256, type: files.type, size: files.size })
    .from(files)
    .where(inArray(files.sha256, [...new Set(sha256s)].slice(0, 1000)));
  for (const r of rows) if (audioTypes[r.type]) out.set(r.sha256, { type: r.type, size: r.size });
  return out;
}

/**
 * Signed addresses for listening, good for six hours. Check access before calling: anyone holding one can listen
 * until it runs out. The browser streams from storage directly, with seeking.
 */
export async function listenURLs(tracks: { sha256: string; type: string }[]): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  if (!filesConfigured() || !tracks.length) return out;
  const validUntil = Date.now() + listenHours * 3_600_000;
  const token = await issueSignedToken({ pathname: "*", operations: ["get"], validUntil });
  for (const t of tracks) {
    const { presignedUrl } = await presignUrl(token, { operation: "get", access: "private", pathname: audioPath(t.sha256, t.type), validUntil });
    out.set(t.sha256, presignedUrl);
  }
  return out;
}

/** Whether a track's file is in storage (for the owners' page and checks). */
export async function trackInStorage(sha256: string, type: string): Promise<boolean> {
  return head(audioPath(sha256, type), { access: "private" } as never)
    .then(() => true)
    .catch(() => false);
}
