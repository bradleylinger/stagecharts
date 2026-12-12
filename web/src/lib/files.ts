import "server-only";
import { eq } from "drizzle-orm";
import { get, put } from "@vercel/blob";
import { db } from "@/db";
import { files, memberships, teams } from "@/db/schema";
import { canSendSets, teamSettings } from "@/lib/settings";
import { TeamError } from "@/lib/teams";

// PDF charts in private Vercel Blob storage, named by their SHA-256. They're only ever served through the site,
// after checking the reader is on a team whose set lists the file (see the set's files route).
// Set on Vercel when a Blob store is connected to the project: BLOB_READ_WRITE_TOKEN (or BLOB_STORE_ID with OIDC).

export const filesConfigured = () => Boolean(process.env.BLOB_READ_WRITE_TOKEN || process.env.BLOB_STORE_ID);

/** Requests to a function stop at about 4.5 MB on Vercel; this leaves room for headers. */
export const maxUpload = 4_000_000;

export const pdfPath = (sha256: string) => `pdf/${sha256}.pdf`;
const pathname = pdfPath;

async function hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", bytes as Uint8Array<ArrayBuffer>);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Stores a PDF the app sends for a set. Only people who can send sets to some team can upload. */
export async function storePDF(userId: string, sha256: string, bytes: Uint8Array): Promise<{ stored: boolean }> {
  if (!filesConfigured()) throw new TeamError(503, "PDF storage isn't set up on the website yet. Songs with charts still send.");
  const d = await db();
  const mine = await d
    .select({ role: memberships.role, settings: teams.settings })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(eq(memberships.userId, userId));
  let sender = false;
  for (const m of mine) if (canSendSets(m.role, await teamSettings(m.settings))) sender = true;
  if (!sender) throw new TeamError(403, "Only people who can send sets to a team can send PDFs.");
  if (bytes.length > maxUpload) throw new TeamError(413, "That PDF is over 4 MB. Make it smaller and send the set again.");
  if (new TextDecoder().decode(bytes.subarray(0, 5)) !== "%PDF-") throw new TeamError(415, "That file isn't a PDF.");
  if ((await hex(bytes)) !== sha256) throw new TeamError(400, "The PDF didn't arrive whole. Send the set again.");

  const [have] = await d.select({ sha256: files.sha256 }).from(files).where(eq(files.sha256, sha256));
  if (have) return { stored: false };
  await put(pathname(sha256), Buffer.from(bytes), {
    access: "private",
    contentType: "application/pdf",
    addRandomSuffix: false,
    allowOverwrite: true,
  });
  await d.insert(files).values({ sha256, size: bytes.length, type: "application/pdf", uploadedBy: userId }).onConflictDoNothing();
  return { stored: true };
}

/** The PDF's bytes as a stream, or null when it was never uploaded. Check access before calling. */
export async function readPDF(sha256: string): Promise<ReadableStream<Uint8Array> | null> {
  if (!filesConfigured()) return null;
  const r = await get(pathname(sha256), { access: "private" });
  return r && r.statusCode === 200 ? r.stream : null;
}

/** Whether the PDF reached the website (it's in storage), so the page can say so instead of showing an error. */
export async function pdfStored(sha256: string): Promise<boolean> {
  if (!filesConfigured()) return false;
  const [r] = await (await db()).select({ sha256: files.sha256 }).from(files).where(eq(files.sha256, sha256));
  return Boolean(r);
}
