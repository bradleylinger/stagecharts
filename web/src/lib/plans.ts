import "server-only";
import { and, asc, desc, eq, inArray, isNull, or, gt } from "drizzle-orm";
import { db } from "@/db";
import { entitlements, memberships, teams } from "@/db/schema";
import { ownerSetting } from "@/lib/settings";

// What someone has paid for (or been given), from the entitlements table. Purchases arrive from Stripe (Mac and
// web), the App Store (iPad and iPhone) and owners' grants; this file is the only place that decides what they add
// up to. "Never locked out": a lapsed plan only pauses planning on the website (starting teams, sending sets);
// reading sets is always free, and the app keeps working on its own.

export type PlanName = "leader" | "church";
export type PlanSource = "beta" | "free" | "stripe" | "apple" | "grant" | "team";

/** What GET /api/v1/me reports. `name` keeps its two original values; `tier` says which paid plan it is. */
export type Plan = {
  name: "leader" | "band";
  source: PlanSource;
  /** Which paid plan gives it: Leader, or a Church team plan (which includes the production desk). */
  tier?: PlanName;
  /** When it renews or ends, if it does. */
  until?: string | null;
  renews?: boolean;
  /** For a Church team plan, the team it belongs to. */
  team?: { id: string; name: string };
  /** What the plan includes, for the app to show the right tools. "planning" = leading; "production" = the booth. */
  includes: ("planning" | "production")[];
};

/** How many of a team's leaders a Church team plan covers. */
export const churchSeats = 3;

const live = ["active", "trialing", "past_due"];
const activeNow = () => and(inArray(entitlements.status, live), or(isNull(entitlements.endsAt), gt(entitlements.endsAt, new Date())));

type Row = typeof entitlements.$inferSelect;
const rank = (r: Row) => (r.plan === "church" ? 2 : 1);

/** The person's plan right now. */
export async function planFor(userId: string): Promise<Plan> {
  const d = await db();
  const own = await d
    .select()
    .from(entitlements)
    .where(and(eq(entitlements.userId, userId), activeNow()))
    .orderBy(desc(entitlements.endsAt));
  const best = own.sort((a, b) => rank(b) - rank(a))[0];

  // A Church team plan on a team they lead, if they hold one of its leader seats (the first three leaders).
  const led = await d
    .select({ teamId: memberships.teamId, name: teams.name })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(and(eq(memberships.userId, userId), eq(memberships.role, "leader")));
  let church: { row: Row; team: { id: string; name: string } } | null = null;
  if (led.length) {
    const teamRows = await d
      .select()
      .from(entitlements)
      .where(and(inArray(entitlements.teamId, led.map((l) => l.teamId)), eq(entitlements.plan, "church"), activeNow()));
    for (const r of teamRows) {
      if (await holdsSeat(r.teamId!, userId)) {
        church = { row: r, team: { id: r.teamId!, name: led.find((l) => l.teamId === r.teamId)!.name } };
        break;
      }
    }
  }

  if (church && (!best || best.plan !== "church"))
    return {
      name: "leader",
      source: "team",
      tier: "church",
      until: church.row.endsAt?.toISOString() ?? null,
      renews: church.row.renews === 1,
      team: church.team,
      includes: ["planning", "production"],
    };
  if (best)
    return {
      name: "leader",
      source: best.source as PlanSource,
      tier: best.plan,
      until: best.endsAt?.toISOString() ?? null,
      renews: best.renews === 1,
      includes: best.plan === "church" ? ["planning", "production"] : ["planning"],
    };
  if (await ownerSetting("betaLeaderForEveryone")) return { name: "leader", source: "beta", includes: ["planning", "production"] };
  return { name: "band", source: "free", includes: [] };
}

/** Whether the person is one of the first `churchSeats` leaders of the team (by when they became a leader on it). */
async function holdsSeat(teamId: string, userId: string): Promise<boolean> {
  const leaders = await (await db())
    .select({ userId: memberships.userId })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.role, "leader")))
    .orderBy(asc(memberships.createdAt), asc(memberships.userId))
    .limit(churchSeats);
  return leaders.some((l) => l.userId === userId);
}

/** Whether the person can lead (start teams, send sets): any paid plan, or the beta. */
export async function canLead(userId: string): Promise<boolean> {
  return (await planFor(userId)).name === "leader";
}

/**
 * Whether a team can receive new sets: one of its leaders has a plan, or the team has a Church team plan. Then
 * whoever the team lets send (production too, if it allows) can send, without a plan of their own.
 */
export async function teamCanReceive(teamId: string): Promise<boolean> {
  const d = await db();
  const [teamPlan] = await d
    .select({ id: entitlements.id })
    .from(entitlements)
    .where(and(eq(entitlements.teamId, teamId), activeNow()))
    .limit(1);
  if (teamPlan) return true;
  const leaders = await d
    .select({ userId: memberships.userId })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.role, "leader")));
  for (const l of leaders) if (await canLead(l.userId)) return true;
  return false;
}

/**
 * Records a purchase or grant, or updates the one with the same external ID (a renewal, cancellation or refund).
 * Exactly one of userId and teamId.
 */
export async function recordEntitlement(e: {
  userId?: string | null;
  teamId?: string | null;
  plan: PlanName;
  source: "stripe" | "apple" | "grant";
  externalId: string;
  status: string;
  endsAt: Date | null;
  renews: boolean;
  detail?: Record<string, unknown>;
}) {
  if (Boolean(e.userId) === Boolean(e.teamId)) throw new Error("An entitlement belongs to a person or a team, not both.");
  const values = {
    userId: e.userId ?? null,
    teamId: e.teamId ?? null,
    plan: e.plan,
    source: e.source,
    externalId: e.externalId,
    status: e.status,
    endsAt: e.endsAt,
    renews: e.renews ? 1 : 0,
    detail: e.detail ?? null,
    updatedAt: new Date(),
  };
  await (await db())
    .insert(entitlements)
    .values(values)
    .onConflictDoUpdate({ target: entitlements.externalId, set: values });
}

/** Changes the status (and optionally the end) of an existing entitlement, found by its external ID. */
export async function updateEntitlement(externalId: string, change: { status?: string; endsAt?: Date | null; renews?: boolean }) {
  const set: Partial<typeof entitlements.$inferInsert> = { updatedAt: new Date() };
  if (change.status) set.status = change.status;
  if (change.endsAt !== undefined) set.endsAt = change.endsAt;
  if (change.renews !== undefined) set.renews = change.renews ? 1 : 0;
  await (await db()).update(entitlements).set(set).where(eq(entitlements.externalId, externalId));
}

/** The entitlement a provider's ID names, if any. */
export async function entitlementByExternalId(externalId: string) {
  const [r] = await (await db()).select().from(entitlements).where(eq(entitlements.externalId, externalId));
  return r ?? null;
}

/** Every entitlement, newest first, for the owners' page. */
export async function allEntitlements(limit = 50) {
  return (await db()).select().from(entitlements).orderBy(desc(entitlements.createdAt)).limit(limit);
}
