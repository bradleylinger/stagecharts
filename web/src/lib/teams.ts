import "server-only";
import { and, asc, count, eq, ne } from "drizzle-orm";
import { db } from "@/db";
import { memberships, teams, users } from "@/db/schema";
import { ensureUser, type TeamRole } from "@/lib/account";
import { brand } from "@/lib/brand";
import { canLead, teamPlanStatus, type TeamPlanStatus } from "@/lib/plans";
import { canSendSets, chooseTeamSettings, ownerSetting, teamSettings, type SendSets } from "@/lib/settings";

// Teams, their members and their invite links. The app's /api/v1/teams routes and the web pages both call these,
// so a rule lives in one place. Every refusal is a TeamError whose message is shown to the person as-is.

export class TeamError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

export const roles: readonly TeamRole[] = ["leader", "band", "production"];
export const isRole = (v: unknown): v is TeamRole => roles.includes(v as TeamRole);

/** What the API answers for a team. Add fields freely; never rename or remove one (the app reads it). */
export type TeamDetail = {
  team: { id: string; name: string; role: TeamRole };
  members: { id: string; name: string | null; email: string | null; role: TeamRole; you: boolean }[];
  /** Leaders only: the link to share, or null while it's turned off. Absent for everyone else. */
  invite?: { code: string; url: string } | null;
  /** The team's settings: what applies now, and (for leaders) whether the team chose it or follows the default. */
  settings: { sendSets: SendSets; sendSetsChosen?: boolean };
  /**
   * What this person can do here. A hint for showing buttons: the website still checks each request, and an app
   * that doesn't have this yet should offer the action and show the website's answer.
   */
  can: { sendSets: boolean; manage: boolean };
  /** Leaders only: whether the team can receive new sets, and which plan lets it. */
  plan?: TeamPlanStatus;
};

const notFound = () => new TeamError(404, "That team doesn't exist, or you're not on it.");
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Where invite links point: the live site in production, else this deployment or the local dev server. */
export function siteOrigin(): string {
  if (process.env.VERCEL_ENV === "production") return brand.wwwURL;
  if (process.env.VERCEL_URL) return `https://${process.env.VERCEL_URL}`;
  return "http://localhost:3000";
}

// Lowercase letters and digits without the look-alikes (0/o, 1/l/i), so a code read aloud still works.
const alphabet = "abcdefghjkmnpqrstuvwxyz23456789";

function newCode(): string {
  const out: string[] = [];
  const bytes = new Uint8Array(32);
  while (out.length < 10) {
    crypto.getRandomValues(bytes);
    for (const b of bytes) if (b < 248 && out.length < 10) out.push(alphabet[b % alphabet.length]);
  }
  return out.join("");
}

const cleanCode = (code: string) => code.toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 32);
const invite = (code: string | null) => (code ? { code, url: `${siteOrigin()}/join/${code}` } : null);

function cleanName(v: unknown): string {
  const name = typeof v === "string" ? v.replace(/\s+/g, " ").trim() : "";
  if (!name) throw new TeamError(400, "Give the team a name.");
  if (name.length > 80) throw new TeamError(400, "Keep the team name under 80 characters.");
  return name;
}

export async function roleIn(teamId: string, userId: string): Promise<TeamRole | null> {
  if (!uuid.test(teamId)) return null;
  const d = await db();
  const [m] = await d
    .select({ role: memberships.role })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.userId, userId)));
  return m?.role ?? null;
}

export async function leaderOf(teamId: string, userId: string) {
  const role = await roleIn(teamId, userId);
  if (!role) throw notFound();
  if (role !== "leader") throw new TeamError(403, "Only the team's leaders can do that.");
}

async function leaderCount(teamId: string): Promise<number> {
  const d = await db();
  const [r] = await d
    .select({ n: count() })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.role, "leader")));
  return r?.n ?? 0;
}

/** The teams the person is on, by name. */
export async function teamsOf(userId: string) {
  const d = await db();
  return d
    .select({ id: teams.id, name: teams.name, role: memberships.role })
    .from(memberships)
    .innerJoin(teams, eq(teams.id, memberships.teamId))
    .where(eq(memberships.userId, userId))
    .orderBy(asc(teams.name));
}

export async function teamDetail(teamId: string, userId: string): Promise<TeamDetail> {
  const role = await roleIn(teamId, userId);
  if (!role) throw notFound();
  const d = await db();
  const [t] = await d.select().from(teams).where(eq(teams.id, teamId));
  if (!t) throw notFound();
  const rows = await d
    .select({ id: users.id, name: users.name, email: users.email, role: memberships.role, joined: memberships.createdAt })
    .from(memberships)
    .innerJoin(users, eq(users.id, memberships.userId))
    .where(eq(memberships.teamId, teamId))
    .orderBy(asc(memberships.createdAt));
  const leader = role === "leader";
  const order = (r: TeamRole) => roles.indexOf(r);
  const s = await teamSettings(t.settings);
  return {
    team: { id: t.id, name: t.name, role },
    // Members see each other's names; only leaders see email addresses.
    members: rows
      .map((m) => ({ id: m.id, name: m.name, email: leader || m.id === userId ? m.email : null, role: m.role, you: m.id === userId }))
      .sort((a, b) => order(a.role) - order(b.role)),
    ...(leader ? { invite: invite(t.inviteCode) } : {}),
    settings: leader ? { sendSets: s.sendSets, sendSetsChosen: Boolean(s.chosen.sendSets) } : { sendSets: s.sendSets },
    can: { sendSets: canSendSets(role, s), manage: leader },
    ...(leader ? { plan: await teamPlanStatus(teamId) } : {}),
  };
}

/** Checks the person may send sets to the team (its leaders, and production if the team allows), and returns their role. */
export async function senderOf(teamId: string, userId: string): Promise<TeamRole> {
  const role = await roleIn(teamId, userId);
  if (!role) throw notFound();
  if (role === "leader") return role;
  const [t] = await (await db()).select({ settings: teams.settings }).from(teams).where(eq(teams.id, teamId));
  if (!canSendSets(role, await teamSettings(t?.settings))) {
    const s = await teamSettings(t?.settings);
    throw new TeamError(403, s.sendSets === "leaders" ? "Only the team's leaders can send sets to it." : "Only the team's leaders and production can send sets to it.");
  }
  return role;
}

/** Starts a team with the person as its leader and an invite link already on. */
export async function createTeam(userId: string, rawName: unknown): Promise<TeamDetail> {
  const name = cleanName(rawName);
  await ensureUser(userId);
  if (!(await canLead(userId))) throw new TeamError(402, "Starting a team needs the Leader plan. You can still join teams for free.");
  const d = await db();
  const [t] = await d.insert(teams).values({ name, createdBy: userId, inviteCode: newCode() }).returning({ id: teams.id });
  await d.insert(memberships).values({ teamId: t.id, userId, role: "leader" });
  return teamDetail(t.id, userId);
}

/** A team started by buying a Church team plan for it: the purchase is the plan, so there's no plan check. */
export async function createPaidTeam(userId: string, rawName: unknown): Promise<string> {
  const name = cleanName(rawName);
  await ensureUser(userId);
  const d = await db();
  const [t] = await d.insert(teams).values({ name, createdBy: userId, inviteCode: newCode() }).returning({ id: teams.id });
  await d.insert(memberships).values({ teamId: t.id, userId, role: "leader" });
  return t.id;
}

/**
 * The person's own team: the first one they lead, made on first use. This is how every leader "gets a team
 * automatically" without people who only join a band ending up with an empty team of their own.
 */
export async function ownTeam(userId: string): Promise<{ detail: TeamDetail; created: boolean }> {
  const d = await db();
  const [led] = await d
    .select({ id: memberships.teamId })
    .from(memberships)
    .where(and(eq(memberships.userId, userId), eq(memberships.role, "leader")))
    .orderBy(asc(memberships.createdAt))
    .limit(1);
  if (led) return { detail: await teamDetail(led.id, userId), created: false };
  const u = await ensureUser(userId);
  const first = u.name?.split(" ")[0];
  const made = await createTeam(userId, first ? `${first}'s team` : "My team");
  // Two taps (or two devices) at once can each make a team. The earliest wins; the other, still empty, goes.
  const [earliest] = await d
    .select({ id: memberships.teamId })
    .from(memberships)
    .where(and(eq(memberships.userId, userId), eq(memberships.role, "leader")))
    .orderBy(asc(memberships.createdAt), asc(memberships.teamId))
    .limit(1);
  if (earliest && earliest.id !== made.team.id && made.members.length === 1) {
    await d.delete(teams).where(eq(teams.id, made.team.id));
    return { detail: await teamDetail(earliest.id, userId), created: false };
  }
  return { detail: made, created: true };
}

export async function renameTeam(teamId: string, userId: string, rawName: unknown): Promise<TeamDetail> {
  const name = cleanName(rawName);
  await leaderOf(teamId, userId);
  await (await db()).update(teams).set({ name }).where(eq(teams.id, teamId));
  return teamDetail(teamId, userId);
}

/**
 * PATCH a team: {"name"} renames it, {"settings": {"sendSets": "leaders" | "leaders-production" | null}} changes
 * what it lets people do (null follows the default). Either or both; leaders only.
 */
export async function updateTeam(teamId: string, userId: string, change: Record<string, unknown>): Promise<TeamDetail> {
  const name = change.name === undefined ? undefined : cleanName(change.name);
  const settings = change.settings;
  if (name === undefined && settings === undefined) throw new TeamError(400, "Send the team's new name or settings.");
  if (settings !== undefined && (!settings || typeof settings !== "object" || Array.isArray(settings)))
    throw new TeamError(400, "Settings must be an object, like {\"sendSets\": \"leaders\"}.");
  await leaderOf(teamId, userId);
  const d = await db();
  if (settings) {
    const [t] = await d.select({ settings: teams.settings }).from(teams).where(eq(teams.id, teamId));
    try {
      await chooseTeamSettings(teamId, t?.settings, settings as Record<string, unknown>);
    } catch (e) {
      throw new TeamError(400, (e as Error).message);
    }
  }
  if (name !== undefined) await d.update(teams).set({ name }).where(eq(teams.id, teamId));
  return teamDetail(teamId, userId);
}

export async function deleteTeam(teamId: string, userId: string) {
  await leaderOf(teamId, userId);
  await (await db()).delete(teams).where(eq(teams.id, teamId));
}

/** Turns the invite link on with a fresh code (the old link stops working), or off. */
export async function setInvite(teamId: string, userId: string, on: boolean): Promise<TeamDetail> {
  await leaderOf(teamId, userId);
  await (await db()).update(teams).set({ inviteCode: on ? newCode() : null }).where(eq(teams.id, teamId));
  return teamDetail(teamId, userId);
}

/** What the /join page shows before anyone signs in: just the team's name and who leads it. */
export async function invitePreview(code: string): Promise<{ team: { id: string; name: string }; leader: string | null } | null> {
  const c = cleanCode(code);
  if (c.length < 6) return null;
  const d = await db();
  const [t] = await d.select({ id: teams.id, name: teams.name }).from(teams).where(eq(teams.inviteCode, c));
  if (!t) return null;
  const [lead] = await d
    .select({ name: users.name })
    .from(memberships)
    .innerJoin(users, eq(users.id, memberships.userId))
    .where(and(eq(memberships.teamId, t.id), eq(memberships.role, "leader")))
    .orderBy(asc(memberships.createdAt))
    .limit(1);
  return { team: t, leader: lead?.name?.split(" ")[0] ?? null };
}

/** Joins the team behind an invite code as band. Someone already on the team keeps their role. */
export async function joinTeam(code: string, userId: string): Promise<{ detail: TeamDetail; joined: boolean }> {
  const preview = await invitePreview(code);
  if (!preview) throw new TeamError(404, "That invite link doesn't work anymore. Ask your leader for a new one.");
  if (!(await ownerSetting("joiningTeams")))
    throw new TeamError(503, "Joining teams is paused for a little while. Your link will still work, so try again later.");
  await ensureUser(userId);
  const d = await db();
  const added = await d
    .insert(memberships)
    .values({ teamId: preview.team.id, userId, role: "band" })
    .onConflictDoNothing()
    .returning({ userId: memberships.userId });
  return { detail: await teamDetail(preview.team.id, userId), joined: added.length > 0 };
}

export async function setRole(teamId: string, userId: string, memberId: string, role: unknown): Promise<TeamDetail> {
  if (!isRole(role)) throw new TeamError(400, "The role must be leader, band or production.");
  await leaderOf(teamId, userId);
  const current = await roleIn(teamId, memberId);
  if (!current) throw new TeamError(404, "That person isn't on this team.");
  if (current === "leader" && role !== "leader" && (await leaderCount(teamId)) < 2)
    throw new TeamError(409, "A team needs a leader. Make someone else a leader first.");
  const d = await db();
  const where = and(eq(memberships.teamId, teamId), eq(memberships.userId, memberId));
  await d.update(memberships).set({ role }).where(where);
  // Two leaders stepping down at the same moment could each see the other still leading. Without transactions on
  // the database driver, check again afterwards and undo this change if the team was left without a leader.
  if (current === "leader" && role !== "leader" && (await leaderCount(teamId)) === 0) {
    await d.update(memberships).set({ role: "leader" }).where(where);
    throw new TeamError(409, "A team needs a leader. Make someone else a leader first.");
  }
  return teamDetail(teamId, userId);
}

/**
 * Takes someone off a team: a leader removing anyone, or a person leaving. The last person to leave deletes the
 * team; the last leader can't leave while others are on it.
 */
export async function removeMember(teamId: string, userId: string, memberId: string): Promise<{ teamDeleted: boolean }> {
  if (memberId !== userId) await leaderOf(teamId, userId);
  const role = await roleIn(teamId, memberId);
  if (!role) throw memberId === userId ? notFound() : new TeamError(404, "That person isn't on this team.");
  const d = await db();
  const [others] = await d
    .select({ n: count() })
    .from(memberships)
    .where(and(eq(memberships.teamId, teamId), ne(memberships.userId, memberId)));
  if (!others?.n) {
    await d.delete(teams).where(eq(teams.id, teamId));
    return { teamDeleted: true };
  }
  const needsLeader = new TeamError(409, "A team needs a leader. Make someone else a leader first, or delete the team.");
  if (role === "leader" && (await leaderCount(teamId)) < 2) throw needsLeader;
  const [gone] = await d
    .delete(memberships)
    .where(and(eq(memberships.teamId, teamId), eq(memberships.userId, memberId)))
    .returning();
  // As in setRole: if a simultaneous change left nobody leading, put this person back and refuse.
  if (gone && role === "leader" && (await leaderCount(teamId)) === 0) {
    await d.insert(memberships).values(gone).onConflictDoNothing();
    throw needsLeader;
  }
  return { teamDeleted: false };
}
