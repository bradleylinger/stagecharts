import "server-only";
import { databaseConfigured } from "@/db";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { fail, ok } from "@/lib/api";
import { TeamError } from "@/lib/teams";

// Shared by the signed-in /api/v1 routes: who's asking, and turning a refusal into a reply the app shows as-is.

/** The signed-in person's ID, or the reply to send instead (503 before accounts are set up, 401 when signed out). */
export async function person(): Promise<string | Response> {
  if (!accountsConfigured() || !databaseConfigured()) return fail(503, "Accounts aren't open yet.");
  return (await signedInUserID()) ?? fail(401, "Sign in first.");
}

/** Runs a signed-in request: `work` gets the person's ID and returns the body to send. */
export async function signedIn(work: (userId: string) => Promise<unknown>, status = 200): Promise<Response> {
  const id = await person();
  if (id instanceof Response) return id;
  try {
    return ok(await work(id), status);
  } catch (e) {
    return refusal(e);
  }
}

/** A thrown TeamError as its own reply; anything else is logged and answered with a 500. */
export function refusal(e: unknown): Response {
  if (e instanceof TeamError) return fail(e.status, e.message);
  console.error(e);
  return fail(500, "Something went wrong on the server. Try again in a minute.");
}
