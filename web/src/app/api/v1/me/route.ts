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

/**
 * Deletes the account and everything that belongs only to it. The app asks first; this doesn't. The app may send
 * `{"appleAuthorizationCode": "…"}` from asking the person to confirm with Apple, so their Apple sign-in for Cues
 * is revoked for certain; without it the website uses the token Clerk holds.
 */
export async function DELETE(req: Request) {
  const id = await who();
  if (id instanceof Response) return id;
  let appleAuthorizationCode: string | undefined;
  try {
    const text = (await req.text()).slice(0, 10_000);
    const code = text ? JSON.parse(text)?.appleAuthorizationCode : undefined;
    if (typeof code === "string" && code.length < 2000) appleAuthorizationCode = code;
  } catch {}
  try {
    await deleteAccount(id, { appleAuthorizationCode });
    return ok({ deleted: true });
  } catch (e) {
    console.error(e);
    return fail(500, "Couldn't delete your account. Try again, or email us and we'll do it.");
  }
}
