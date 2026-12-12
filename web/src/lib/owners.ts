import "server-only";
import { count, desc, eq, ilike, or, sql } from "drizzle-orm";
import { db } from "@/db";
import { memberships, sets, teams, users } from "@/db/schema";

// The people who run Cues. Set on Vercel by the owner (not in the repo, which is public):
//   OWNER_USER_IDS   Clerk user IDs, comma-separated, e.g. user_2abc…,user_3def…
// Nobody else can see /admin or change owner settings; to them /admin doesn't exist.

export function isOwner(userId: string | null): userId is string {
  if (!userId) return false;
  const owners = (process.env.OWNER_USER_IDS ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  return owners.includes(userId);
}

export type Overview = {
  totals: { people: number; teams: number; sets: number };
  people: { id: string; name: string | null; email: string | null; createdAt: Date; seenAt: Date; teams: number }[];
  teams: { id: string; name: string; createdAt: Date; members: number; sets: number }[];
};

/** Totals, plus the newest people and teams, or those matching `q` (part of a name or email). */
export async function overview(q?: string): Promise<Overview> {
  const d = await db();
  const [[p], [t], [s]] = await Promise.all([
    d.select({ n: count() }).from(users),
    d.select({ n: count() }).from(teams),
    d.select({ n: count() }).from(sets),
  ]);
  const like = q?.trim() ? `%${q.trim().replace(/[%_\\]/g, (c) => `\\${c}`)}%` : null;
  const teamCount = sql<number>`(select count(*)::int from ${memberships} where ${memberships.userId} = ${users.id})`;
  const people = await d
    .select({ id: users.id, name: users.name, email: users.email, createdAt: users.createdAt, seenAt: users.seenAt, teams: teamCount })
    .from(users)
    .where(like ? or(ilike(users.email, like), ilike(users.name, like), eq(users.id, q!.trim())) : undefined)
    .orderBy(desc(users.createdAt))
    .limit(25);
  const teamRows = await d
    .select({
      id: teams.id,
      name: teams.name,
      createdAt: teams.createdAt,
      members: sql<number>`(select count(*)::int from ${memberships} where ${memberships.teamId} = ${teams.id})`,
      sets: sql<number>`(select count(*)::int from ${sets} where ${sets.teamId} = ${teams.id})`,
    })
    .from(teams)
    .where(like ? ilike(teams.name, like) : undefined)
    .orderBy(desc(teams.createdAt))
    .limit(25);
  return { totals: { people: p.n, teams: t.n, sets: s.n }, people, teams: teamRows };
}
