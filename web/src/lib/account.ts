import "server-only";
import { auth, clerkClient } from "@clerk/nextjs/server";
import { and, asc, eq, ne } from "drizzle-orm";
import { db } from "@/db";
import { memberships, teams, users } from "@/db/schema";
import { revokeAppleSignIn, type AppleEvent } from "@/lib/apple";
import { planFor, type Plan } from "@/lib/plans";
import { canSendSets, teamSettings } from "@/lib/settings";

// Sign-in is Clerk's; everything else about a person (teams, later sets and plans) is in our database.
// Set on Vercel by the Clerk integration: NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY and CLERK_SECRET_KEY.

export const accountsConfigured = () =>
  Boolean(process.env.NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY && process.env.CLERK_SECRET_KEY);

export type { Plan };
export type TeamRole = (typeof memberships.$inferSelect)["role"];

/** What GET /api/v1/me answers. Add fields freely; never rename or remove one (the app reads it). */
export type Account = {
  /** appAccountToken: give it to StoreKit with each purchase, so the purchase finds this account. */
  user: { id: string; email: string | null; name: string | null; appAccountToken: string };
  plan: Plan;
  /** `can` says what the person can do on each team: a hint for buttons (the website checks each request). */
  teams: { id: string; name: string; role: TeamRole; can: { sendSets: boolean; manage: boolean } }[];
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
    .select({ id: teams.id, name: teams.name, role: memberships.role, settings: teams.settings })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(eq(memberships.userId, id))
    .orderBy(asc(teams.name));
  return {
    user: { id: u.id, email: u.email, name: u.name, appAccountToken: u.appAccountToken },
    // Purchases, grants, a Church team plan through a team, or the beta (an owner setting, on /admin).
    plan: await planFor(id),
    teams: await Promise.all(
      rows.map(async (t) => ({
        id: t.id,
        name: t.name,
        role: t.role,
        can: { sendSets: canSendSets(t.role, await teamSettings(t.settings)), manage: t.role === "leader" },
      })),
    ),
  };
}

/**
 * Deletes the person everywhere: teams they lead alone (and everything in them), their memberships, their row,
 * then their Clerk user. Our data goes first, so a failure part-way never leaves data without an account.
 */
export async function deleteAccount(id: string, opts: { appleAuthorizationCode?: string; skipApple?: boolean } = {}) {
  // Stop their web subscriptions renewing first: if Stripe can't be reached, nothing is deleted and they can try
  // again, rather than an account that's gone and still being charged. (App Store ones are Apple's to cancel.)
  const { stopRenewing } = await import("@/lib/stripe");
  const stopped = await stopRenewing(id);
  if (stopped) console.info(`Deleting ${id}: ${stopped} Stripe subscription(s) set to end`);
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
  // Two co-leaders deleting their accounts at the same moment could each see the other still leading. Any team left
  // with members but no leader gets its longest-standing member as leader, so it never ends up locked.
  for (const { teamId } of led) {
    const rows = await d
      .select({ userId: memberships.userId, role: memberships.role })
      .from(memberships)
      .where(eq(memberships.teamId, teamId))
      .orderBy(asc(memberships.createdAt));
    if (rows.length && !rows.some((r) => r.role === "leader"))
      await d
        .update(memberships)
        .set({ role: "leader" })
        .where(and(eq(memberships.teamId, teamId), eq(memberships.userId, rows[0].userId)));
  }
  const clerk = await clerkClient();
  // Apple requires apps with Sign in with Apple to revoke the person's Apple sign-in when they delete their account.
  if (!opts.skipApple) {
    const apple = await revokeAppleSignIn(id, {
      authorizationCode: opts.appleAuthorizationCode,
      clerkTokens: async () => {
        const u = await clerk.users.getUser(id).catch(() => null);
        if (!u?.externalAccounts.some((x) => x.provider.endsWith("apple"))) return [];
        const r = await clerk.users.getUserOauthAccessToken(id, "apple").catch(() => null);
        return (r?.data ?? []).map((t) => t.token).filter(Boolean);
      },
    });
    if (apple !== "none") console.info(`Deleting ${id}: Apple sign-in ${apple}`);
  }
  try {
    await clerk.users.deleteUser(id);
  } catch (e) {
    if ((e as { status?: number }).status !== 404) throw e;
  }
}

const relay = /@privaterelay\.appleid\.com$/i;

/**
 * Acts on one of Apple's notifications about a person who signs in with Apple. They stopped using Apple with Cues:
 * sign them out everywhere. They deleted their Apple Account: if they have another way in (a real email address),
 * take Apple off their account and sign them out; if Apple was their only way in, delete the account.
 */
export async function appleEvent(e: AppleEvent): Promise<string> {
  if (e.type !== "consent-revoked" && e.type !== "account-delete") return "nothing to do";
  const clerk = await clerkClient();
  const { data: found } = await clerk.users.searchUsers({ provider: "oauth_apple", providerUserId: [e.sub], limit: 5 });
  if (!found.length) return "no such person";
  const done: string[] = [];
  for (const u of found) {
    const signOut = async () => {
      const { data: sessions } = await clerk.sessions.getSessionList({ userId: u.id, status: "active", limit: 100 });
      await Promise.all(sessions.map((s) => clerk.sessions.revokeSession(s.id).catch(() => null)));
    };
    if (e.type === "consent-revoked") {
      await signOut();
      done.push(`${u.id} signed out`);
      continue;
    }
    const otherWayIn =
      u.emailAddresses.some((m) => m.verification?.status === "verified" && !relay.test(m.emailAddress)) ||
      u.externalAccounts.some((x) => !x.provider.endsWith("apple")) ||
      u.passwordEnabled;
    if (otherWayIn) {
      for (const x of u.externalAccounts.filter((x) => x.provider.endsWith("apple")))
        await clerk.users.deleteUserExternalAccount({ userId: u.id, externalAccountId: x.id });
      await signOut();
      done.push(`${u.id} unlinked from Apple`);
    } else {
      await deleteAccount(u.id, { skipApple: true });
      done.push(`${u.id} deleted`);
    }
  }
  return done.join(", ");
}
