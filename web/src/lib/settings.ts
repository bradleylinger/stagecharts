import "server-only";
import { eq } from "drizzle-orm";
import { db } from "@/db";
import { settings as settingsTable, teams } from "@/db/schema";

// Settings, in two levels.
//
// - Owner settings: chosen on /admin by the people who run Cues. Each has a default here, in the code, and the
//   database holds only the ones changed from it. If the database can't be read, every setting is its default, so
//   a settings problem never breaks the site.
// - Team settings: chosen by a team's leaders on the team page. Anything a team hasn't chosen follows the owners'
//   default for it.
//
// Settings only govern what already needs the website (sending sets, joining teams, plans). The app never waits on
// them: it learns what it can do from answers it already gets (GET /api/v1/me, team details), remembers the last
// answer, and if it doesn't know, it offers the action and shows the website's answer if that's a no.

export type SendSets = "leaders" | "leaders-production";
export const sendSetsChoices: { value: SendSets; label: string }[] = [
  { value: "leaders", label: "Leaders only" },
  { value: "leaders-production", label: "Leaders and production" },
];

type Def =
  | { kind: "switch"; label: string; help: string; default: boolean }
  | { kind: "choice"; label: string; help: string; default: string; choices: { value: string; label: string }[] }
  | { kind: "number"; label: string; help: string; default: number; min: number; max: number }
  /** A day, YYYY-MM-DD, or "" for none. */
  | { kind: "date"; label: string; help: string; default: string };

/** Every owner setting: what /admin shows, and what the site does when nobody has changed it. */
export const ownerDefs = {
  sendingSets: {
    kind: "switch",
    label: "Send to band",
    help: "Turn off to pause sending sets everywhere, for example while something is being fixed. Sets already sent stay readable, and leaders are told to try again later.",
    default: true,
  },
  joiningTeams: {
    kind: "switch",
    label: "Joining teams by invite link",
    help: "Turn off to pause joining everywhere. Invite links keep working once it's back on.",
    default: true,
  },
  betaLeaderForEveryone: {
    kind: "switch",
    label: "Beta: everyone gets the Leader plan",
    help: "While on, every account can start teams and send sets. Turn off when plans go on sale.",
    default: true,
  },
  betaEnds: {
    kind: "date",
    label: "Beta ends",
    help: "The beta Leader plan ends at the end of this day, US Central time. Clear it for no end date. The switch above turns the beta off at any time.",
    default: "2027-01-31",
  },
  churchLeaderSeats: {
    kind: "number",
    label: "Church team plan: leaders covered",
    help: "How many of a team's leaders a Church team plan covers, counting from the first to join. Others need their own plan.",
    default: 3,
    min: 1,
    max: 50,
  },
  churchProductionSeats: {
    kind: "number",
    label: "Church team plan: production members covered",
    help: "How many of a team's production members get the production tools through a Church team plan, counting from the first to join.",
    default: 2,
    min: 0,
    max: 50,
  },
  plansOnSale: {
    kind: "switch",
    label: "Plans on sale on the website",
    help: "Shows Buy on the pricing and account pages. Owners always see it, to test checkout before this is on.",
    default: false,
  },
  stripeTax: {
    kind: "switch",
    label: "Stripe Tax",
    help: "Adds sales tax and VAT at checkout. Turn on only after setting up Stripe Tax (your business address and where you're registered) in Stripe's dashboard; checkout fails until then.",
    default: false,
  },
  testPurchases: {
    kind: "switch",
    label: "Count App Store test purchases",
    help: "Purchases made in TestFlight and Apple's sandbox are free. Turn on only while testing buying a plan; they then count as real plans until they expire.",
    default: false,
  },
  teamSendSets: {
    kind: "choice",
    label: "Who can send sets, for teams that haven't chosen",
    help: "Each team's leaders can choose on their team page; this is what applies until they do.",
    default: "leaders",
    choices: sendSetsChoices,
  },
} satisfies Record<string, Def>;

export type OwnerKey = keyof typeof ownerDefs;
type Widen<T> = T extends boolean ? boolean : T extends number ? number : T extends string ? string : T;
export type OwnerSettings = { [K in OwnerKey]: Widen<(typeof ownerDefs)[K]["default"]> };

const defaults = () => Object.fromEntries(Object.entries(ownerDefs).map(([k, d]) => [k, d.default])) as OwnerSettings;

function valid(key: OwnerKey, v: unknown): boolean {
  const d: Def = ownerDefs[key];
  if (d.kind === "switch") return typeof v === "boolean";
  if (d.kind === "number") return typeof v === "number" && Number.isInteger(v) && v >= d.min && v <= d.max;
  if (d.kind === "date") return v === "" || (typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)));
  return d.choices.some((c) => c.value === v);
}

let cache: { at: number; value: OwnerSettings } | null = null;
const cacheMs = 15_000;

/** The owner settings now: the database's choices over the code's defaults, kept for a few seconds per instance. */
export async function ownerSettings(): Promise<OwnerSettings> {
  if (cache && Date.now() - cache.at < cacheMs) return cache.value;
  const value = defaults();
  try {
    const rows = await (await db()).select().from(settingsTable);
    for (const r of rows) if (r.key in ownerDefs && valid(r.key as OwnerKey, r.value)) (value as Record<string, unknown>)[r.key] = r.value;
  } catch (e) {
    console.error("Settings couldn't be read; using the defaults", e);
    return value; // not cached, so the next request tries again
  }
  cache = { at: Date.now(), value };
  return value;
}

export async function ownerSetting<K extends OwnerKey>(key: K): Promise<OwnerSettings[K]> {
  return (await ownerSettings())[key];
}

/** Changes an owner setting; setting it back to its default removes the row. */
export async function setOwnerSetting(key: string, value: unknown, by: string): Promise<OwnerSettings> {
  if (!(key in ownerDefs)) throw new Error(`No setting called ${key}.`);
  const k = key as OwnerKey;
  if (!valid(k, value)) throw new Error(`That isn't a value ${ownerDefs[k].label} can take.`);
  const d = await db();
  if (value === ownerDefs[k].default) await d.delete(settingsTable).where(eq(settingsTable.key, k));
  else
    await d
      .insert(settingsTable)
      .values({ key: k, value, updatedBy: by })
      .onConflictDoUpdate({ target: settingsTable.key, set: { value, updatedBy: by, updatedAt: new Date() } });
  cache = null;
  return ownerSettings();
}

/** A team's own choices. Only fields listed here are kept; add new ones the same way. */
export type TeamChoices = { sendSets?: SendSets };
export type TeamSettings = { sendSets: SendSets; chosen: TeamChoices };

export function readTeamChoices(raw: unknown): TeamChoices {
  const o = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : {};
  return sendSetsChoices.some((c) => c.value === o.sendSets) ? { sendSets: o.sendSets as SendSets } : {};
}

/** What applies to a team: its own choices, then the owners' defaults. */
export async function teamSettings(raw: unknown): Promise<TeamSettings> {
  const chosen = readTeamChoices(raw);
  const owner = await ownerSettings();
  return { sendSets: chosen.sendSets ?? (owner.teamSendSets as SendSets), chosen };
}

/** Saves a team's choices (the caller checks the person leads the team). `null` for a field means "follow the default". */
export async function chooseTeamSettings(teamId: string, current: unknown, change: Record<string, unknown>): Promise<TeamChoices> {
  const next: Record<string, unknown> = { ...readTeamChoices(current) };
  for (const [k, v] of Object.entries(change)) {
    if (k !== "sendSets") throw new Error(`Teams have no setting called ${k}.`);
    if (v === null) delete next[k];
    else if (sendSetsChoices.some((c) => c.value === v)) next[k] = v;
    else throw new Error("Who can send sets must be leaders or leaders-production.");
  }
  const choices = readTeamChoices(next);
  await (await db()).update(teams).set({ settings: choices }).where(eq(teams.id, teamId));
  return choices;
}

/** Whether someone with this role can send sets to a team with these settings. */
export const canSendSets = (role: string | null, s: TeamSettings) =>
  role === "leader" || (role === "production" && s.sendSets === "leaders-production");

/** Clears the cache; for tests. */
export const forgetSettings = () => {
  cache = null;
};
