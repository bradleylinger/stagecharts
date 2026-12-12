import "server-only";
import { and, inArray, lt } from "drizzle-orm";
import { del, list } from "@vercel/blob";
import { db } from "@/db";
import { files, sets } from "@/db/schema";
import { audioPath } from "@/lib/audio";
import { filesConfigured, pdfPath } from "@/lib/files";
import type { BandChart } from "@/lib/sets";

// What's in file storage, and clearing out what nothing uses: uploads never finished, and PDFs and tracks no sent
// set lists any more (a set re-sent without them, or deleted). Run by an owner from /admin, never on its own.

/** Unfinished uploads older than this are abandoned (upload addresses last two hours). */
const abandonedAfter = 3 * 3_600_000;
/** Files are kept this long even when unused, in case the set that needs them is still on its way. */
const unusedAfter = 7 * 86_400_000;

/** Every file hash a sent set lists. */
async function usedHashes(): Promise<Set<string>> {
  const rows = await (await db()).select({ chart: sets.chart }).from(sets);
  const used = new Set<string>();
  for (const r of rows)
    for (const i of (r.chart as BandChart).items)
      if (i.kind === "song") {
        if (i.pdf) used.add(i.pdf.sha256);
        for (const t of i.tracks ?? []) used.add(t.sha256);
      }
  return used;
}

async function abandonedUploads() {
  const out: { pathname: string; size: number }[] = [];
  let cursor: string | undefined;
  do {
    const page = await list({ prefix: "incoming/", cursor, limit: 1000 });
    for (const b of page.blobs) if (Date.now() - new Date(b.uploadedAt).getTime() > abandonedAfter) out.push({ pathname: b.pathname, size: b.size });
    cursor = page.hasMore ? page.cursor : undefined;
  } while (cursor);
  return out;
}

/** Files older than a week that no sent set lists. */
export async function unusedFiles() {
  const used = await usedHashes();
  const old = await (await db())
    .select({ sha256: files.sha256, type: files.type, size: files.size })
    .from(files)
    .where(lt(files.createdAt, new Date(Date.now() - unusedAfter)));
  return old.filter((f) => !used.has(f.sha256));
}

export type StorageReport = {
  configured: boolean;
  pdfs: { count: number; bytes: number };
  tracks: { count: number; bytes: number };
  unused: { count: number; bytes: number };
  abandoned: { count: number; bytes: number };
};

const tally = (xs: { size: number }[]) => ({ count: xs.length, bytes: xs.reduce((n, x) => n + x.size, 0) });

export async function storageReport(): Promise<StorageReport> {
  const none = { count: 0, bytes: 0 };
  if (!filesConfigured()) return { configured: false, pdfs: none, tracks: none, unused: none, abandoned: none };
  const all = await (await db()).select({ type: files.type, size: files.size }).from(files);
  const [unused, abandoned] = await Promise.all([unusedFiles(), abandonedUploads()]);
  return {
    configured: true,
    pdfs: tally(all.filter((f) => f.type === "application/pdf")),
    tracks: tally(all.filter((f) => f.type !== "application/pdf")),
    unused: tally(unused),
    abandoned: tally(abandoned),
  };
}

/** Deletes abandoned uploads and files no sent set lists (kept a week first). Returns what it removed. */
export async function clearUnused(): Promise<{ files: number; uploads: number; bytes: number }> {
  if (!filesConfigured()) return { files: 0, uploads: 0, bytes: 0 };
  const [found, abandoned] = await Promise.all([unusedFiles(), abandonedUploads()]);
  // Checked again just before deleting, in case a set listing one was sent meanwhile.
  const used = await usedHashes();
  const unused = found.filter((f) => !used.has(f.sha256));
  const d = await db();
  for (let i = 0; i < unused.length; i += 100) {
    const batch = unused.slice(i, i + 100);
    await del(batch.map((f) => (f.type === "application/pdf" ? pdfPath(f.sha256) : audioPath(f.sha256, f.type))));
    await d.delete(files).where(
      and(
        inArray(files.sha256, batch.map((f) => f.sha256)),
        lt(files.createdAt, new Date(Date.now() - unusedAfter)),
      ),
    );
  }
  for (let i = 0; i < abandoned.length; i += 100) await del(abandoned.slice(i, i + 100).map((b) => b.pathname));
  return { files: unused.length, uploads: abandoned.length, bytes: tally(unused).bytes + tally(abandoned).bytes };
}
