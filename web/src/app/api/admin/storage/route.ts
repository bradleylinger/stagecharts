import { fail, ok } from "@/lib/api";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import { clearUnused, storageReport } from "@/lib/storage";

// File storage, for /admin. GET: what's stored and what nothing uses. POST: deletes abandoned uploads and files no
// sent set lists (after a week). Not owners: 404, as if this didn't exist.

export const maxDuration = 300;

async function owner(): Promise<string | Response> {
  const id = accountsConfigured() ? await signedInUserID() : null;
  return isOwner(id) ? id : fail(404, "Not found.");
}

export async function GET() {
  const id = await owner();
  if (id instanceof Response) return id;
  return ok(await storageReport());
}

export async function POST() {
  const id = await owner();
  if (id instanceof Response) return id;
  const done = await clearUnused();
  console.info(`Owner ${id} cleared storage: ${done.files} files, ${done.uploads} abandoned uploads, ${done.bytes} bytes`);
  return ok({ ...done, report: await storageReport() });
}
