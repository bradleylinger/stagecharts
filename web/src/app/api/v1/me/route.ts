import { fail, ok } from "@/lib/api";
import { account, accountsConfigured, deleteAccount, signedInUserID } from "@/lib/account";
import { databaseConfigured } from "@/db";

// The signed-in person: who they are, their plan and their teams. The app sends its Clerk session token as
// `Authorization: Bearer …`; a browser sends Clerk's cookie. Both arrive here the same way.

async function who(): Promise<string | Response> {
  if (!accountsConfigured() || !databaseConfigured()) return fail(503, "Accounts aren't open yet.");
  const id = await signedInUserID();
  return id ?? fail(401, "Sign in first.");
}

export async function GET() {
  const id = await who();
  if (id instanceof Response) return id;
  try {
    return ok(await account(id));
  } catch (e) {
    console.error(e);
    return fail(500, "Couldn't load your account. Try again in a minute.");
  }
}

/** Deletes the account and everything that belongs only to it. The app asks first; this doesn't. */
export async function DELETE() {
  const id = await who();
  if (id instanceof Response) return id;
  try {
    await deleteAccount(id);
    return ok({ deleted: true });
  } catch (e) {
    console.error(e);
    return fail(500, "Couldn't delete your account. Try again, or email us and we'll do it.");
  }
}
