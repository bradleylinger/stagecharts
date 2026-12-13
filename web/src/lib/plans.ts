import "server-only";
import { and, asc, desc, eq, inArray, isNull, or, gt, sql } from "drizzle-orm";
import { db } from "@/db";
import { randomUUID } from "node:crypto";
import { entitlements, memberships, teams, users } from "@/db/schema";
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

/** The beta's end, from the owner setting: the end of that day in US Central time (CST, as the beta ends in winter). */
export function betaEndsAt(day: string): Date | null {
  return day ? new Date(`${day}T23:59:59.999-06:00`) : null;
}

/** Whether the beta still gives everyone Leader: the owners' switch is on and its end date hasn't passed. */
async function betaOpen(): Promise<{ open: boolean; until: Date | null }> {
  if (!(await ownerSetting("betaLeaderForEveryone"))) return { open: false, until: null };
  const until = betaEndsAt(await ownerSetting("betaEnds"));
  return { open: !until || until > new Date(), until };
}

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

  // A Church team plan on a team they lead, if they hold one of its leader seats (the first few leaders; see the owner setting).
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
  const beta = await betaOpen();
  if (beta.open) return { name: "leader", source: "beta", until: beta.until?.toISOString() ?? null, includes: ["planning", "production"] };
  // The production desk of a team with a Church team plan gets the booth's tools, without leading: the first few
  // production members, as many as the owners' setting says.
  const desks = await d
    .select({ teamId: memberships.teamId, name: teams.name, endsAt: entitlements.endsAt, renews: entitlements.renews })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .innerJoin(entitlements, eq(entitlements.teamId, memberships.teamId))
    .where(and(eq(memberships.userId, userId), eq(memberships.role, "production"), eq(entitlements.plan, "church"), activeNow()));
  for (const desk of desks)
    if (await holdsSeat(desk.teamId, userId, "production"))
      return {
        name: "band",
        source: "team",
        tier: "church",
        until: desk.endsAt?.toISOString() ?? null,
        renews: desk.renews === 1,
        team: { id: desk.teamId, name: desk.name },
        includes: ["production"],
      };
  return { name: "band", source: "free", includes: [] };
}

/** Whether the person holds one of a Church team plan's seats for their role: the first few on the team, by when they joined. */
async function holdsSeat(teamId: string, userId: string, role: "leader" | "production" = "leader"): Promise<boolean> {
  const seats = await ownerSetting(role === "leader" ? "churchLeaderSeats" : "churchProductionSeats");
  if (seats < 1) return false;
  const holders = await (await db())
    .select({ userId: memberships.userId })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.role, role)))
    .orderBy(asc(memberships.createdAt), asc(memberships.userId))
    .limit(seats);
  return holders.some((l) => l.userId === userId);
}

/** What lets a team receive new sets, for its leaders: its own Church team plan, a leader's plan, or the beta. */
export type TeamPlanStatus = {
  receives: boolean;
  from: "team" | "leader" | "beta" | "none";
  until?: string | null;
  renews?: boolean;
  /** For a Church team plan: how many leaders and production members it covers. */
  seats?: { leaders: number; production: number };
};

export async function teamPlanStatus(teamId: string): Promise<TeamPlanStatus> {
  const d = await db();
  const [own] = await d
    .select()
    .from(entitlements)
    .where(and(eq(entitlements.teamId, teamId), activeNow()))
    .orderBy(desc(entitlements.endsAt))
    .limit(1);
  if (own)
    return {
      receives: true,
      from: "team",
      until: own.endsAt?.toISOString() ?? null,
      renews: own.renews === 1,
      seats: { leaders: await ownerSetting("churchLeaderSeats"), production: await ownerSetting("churchProductionSeats") },
    };
  const leaders = await d
    .select({ userId: memberships.userId })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.role, "leader")));
  let beta: string | null | undefined;
  for (const l of leaders) {
    const p = await planFor(l.userId);
    if (p.name === "leader" && p.source !== "beta") return { receives: true, from: "leader" };
    if (p.source === "beta") beta = p.until ?? null;
  }
  return beta !== undefined ? { receives: true, from: "beta", until: beta } : { receives: false, from: "none" };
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


/**
 * An owner's gift of a plan, from /admin: to a person (by email or user ID) or a team (by ID), for some months or
 * with no end. Returns the new grant's ID.
 */
export async function grantPlan(g: { who: string; plan: PlanName; months: number | null; by: string; note?: string }): Promise<string> {
  const d = await db();
  const who = g.who.trim();
  let owner: { userId?: string; teamId?: string } | null = null;
  if (/^[0-9a-f-]{36}$/i.test(who)) {
    const [t] = await d.select({ id: teams.id }).from(teams).where(eq(teams.id, who.toLowerCase()));
    if (t) owner = { teamId: t.id };
  }
  if (!owner) {
    const [u] = await d
      .select({ id: users.id })
      .from(users)
      .where(or(eq(users.id, who), eq(sql`lower(${users.email})`, who.toLowerCase())));
    if (u) owner = { userId: u.id };
  }
  if (!owner) throw new Error("No person with that email or user ID, and no team with that ID, has signed in yet.");
  if (g.plan !== "leader" && g.plan !== "church") throw new Error("Choose Leader or Church team.");
  if (owner.teamId && g.plan !== "church") throw new Error("A team can only get the Church team plan.");
  if (g.months !== null && (!Number.isInteger(g.months) || g.months < 1 || g.months > 120)) throw new Error("Months must be 1 to 120, or no end.");
  const endsAt = g.months === null ? null : new Date(Date.now() + g.months * 30.44 * 86_400_000);
  const externalId = `grant:${randomUUID()}`;
  await recordEntitlement({ ...owner, plan: g.plan, source: "grant", externalId, status: "active", endsAt, renews: false, detail: { by: g.by, note: g.note?.slice(0, 200) ?? null } });
  return externalId;
}

/** Ends an owner's grant now. Purchases can't be ended here: they follow Stripe and the App Store. */
export async function endGrant(externalId: string) {
  const row = await entitlementByExternalId(externalId);
  if (!row || row.source !== "grant") throw new Error("That isn't a grant.");
  await updateEntitlement(externalId, { status: "canceled", endsAt: new Date(), renews: false });
}

/** Plans for the owners' page: who has them, newest first. */
export async function planList(limit = 50) {
  return (await db())
    .select({
      externalId: entitlements.externalId,
      plan: entitlements.plan,
      source: entitlements.source,
      status: entitlements.status,
      endsAt: entitlements.endsAt,
      renews: entitlements.renews,
      createdAt: entitlements.createdAt,
      userEmail: users.email,
      userName: users.name,
      teamName: teams.name,
    })
    .from(entitlements)
    .leftJoin(users, eq(users.id, entitlements.userId))
    .leftJoin(teams, eq(teams.id, entitlements.teamId))
    .orderBy(desc(entitlements.createdAt))
    .limit(limit);
}
