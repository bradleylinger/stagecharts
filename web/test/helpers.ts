import assert from "node:assert/strict";
import { db } from "@/db";
import { users } from "@/db/schema";

/** Adds people the way ensureUser would after their first sign-in. */
export async function people(...ids: string[]) {
  const d = await db();
  await d.insert(users).values(ids.map((id) => ({ id, email: `${id}@example.com`, name: id === "lead" ? "Pat Leader" : null }))).onConflictDoNothing();
}

/** Asserts the promise is refused with this status (a TeamError, shown to the person as-is). */
export async function refused(p: Promise<unknown> | (() => unknown), status: number) {
  await assert.rejects(async () => (typeof p === "function" ? p() : p), (e: { status?: number; message: string }) => {
    assert.equal(e.status, status, e.message);
    return true;
  });
}
