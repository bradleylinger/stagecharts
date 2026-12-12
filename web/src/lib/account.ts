import "server-only";
import { auth, clerkClient } from "@clerk/nextjs/server";
import { and, asc, eq, ne } from "drizzle-orm";
import { db } from "@/db";
import { memberships, teams, users } from "@/db/schema";

// Sign-in is Clerk's; everything else about a person (teams, later sets and plans) is in our database.
// Set on Vercel by the Clerk integration: NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY and CLERK_SECRET_KEY.

export const accountsConfigured = () =>
  Boolean(process.env.NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY && process.env.CLERK_SECRET_KEY);

/** During the beta every signed-in person gets the Leader plan. Turn off when purchases arrive. */
export const betaLeaderForEveryone = true;

export type Plan = { name: "leader" | "band"; source: "beta" | "free" };
export type TeamRole = (typeof memberships.$inferSelect)["role"];

/** What GET /api/v1/me answers. Add fields freely; never rename or remove one (the app reads it). */
export type Account = {
  user: { id: string; email: string | null; name: string | null };
  plan: Plan;
  teams: { id: string; name: string; role: TeamRole }[];
};

/** The signed-in person's Clerk user ID, from the web session cookie or the app's Bearer token. */
export async function signedInUserID(): Promise<string | null> {
  if (!accountsConfigured()) return null;
  const { userId } = await auth();
  return userId;
}

/** Our row for the person, made on first sight from their Clerk profile. Call before writing anything that refers to them. */
export async function ensureUser(id: string) {
  const d = await db();
  const [row] = await d.select().from(users).where(eq(users.id, id));
  if (row) {
    if (Date.now() - row.seenAt.getTime() > 3_600_000) await d.update(users).set({ seenAt: new Date() }).where(eq(users.id, id));
    return row;
  }
  const c = await (await clerkClient()).users.getUser(id);
  const email = c.primaryEmailAddress?.emailAddress ?? null;
  const name = [c.firstName, c.lastName].filter(Boolean).join(" ") || null;
  await d.insert(users).values({ id, email, name }).onConflictDoNothing();
  const [made] = await d.select().from(users).where(eq(users.id, id));
  return made;
}

export async function account(id: string): Promise<Account> {
  const u = await ensureUser(id);
  const d = await db();
  const rows = await d
    .select({ id: teams.id, name: teams.name, role: memberships.role })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(eq(memberships.userId, id))
    .orderBy(asc(teams.name));
  return {
    user: { id: u.id, email: u.email, name: u.name },
    plan: betaLeaderForEveryone ? { name: "leader", source: "beta" } : { name: "band", source: "free" },
    teams: rows,
  };
}

/**
 * Deletes the person everywhere: teams they lead alone (and everything in them), their memberships, their row,
 * then their Clerk user. Our data goes first, so a failure part-way never leaves data without an account.
 */
export async function deleteAccount(id: string) {
  const d = await db();
  const led = await d
    .select({ teamId: memberships.teamId })
    .from(memberships)
    .where(and(eq(memberships.userId, id), eq(memberships.role, "leader")));
  for (const { teamId } of led) {
    const [other] = await d
      .select({ userId: memberships.userId })
      .from(memberships)
      .where(and(eq(memberships.teamId, teamId), eq(memberships.role, "leader"), ne(memberships.userId, id)))
      .limit(1);
    if (!other) await d.delete(teams).where(eq(teams.id, teamId));
  }
  await d.delete(users).where(eq(users.id, id));
  // To do when Sign in with Apple is switched on: Apple requires revoking the person's Apple token on deletion.
  // Clerk doesn't document doing it, so call Apple's /auth/revoke here with the token Clerk holds.
  try {
    await (await clerkClient()).users.deleteUser(id);
  } catch (e) {
    if ((e as { status?: number }).status !== 404) throw e;
  }
}
