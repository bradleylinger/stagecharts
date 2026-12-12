import "server-only";
import { eq } from "drizzle-orm";
import { db } from "@/db";
import { users } from "@/db/schema";
import { ensureUser } from "@/lib/account";
import { TeamError } from "@/lib/teams";

// How someone likes charts on the band pages, saved to their account so their phone and laptop match.

export type BandView = {
  /** Text size in CSS pixels. */
  size: number;
  dark: boolean;
  chords: boolean;
  /** Capo by song (the app's song file name). Missing = no capo. */
  capo: Record<string, number>;
};

export const defaultView: BandView = { size: 20, dark: false, chords: true, capo: {} };

function clean(v: unknown): BandView {
  const o = (v && typeof v === "object" ? v : {}) as Record<string, unknown>;
  const capo: Record<string, number> = {};
  if (o.capo && typeof o.capo === "object")
    for (const [k, n] of Object.entries(o.capo as Record<string, unknown>).slice(-500))
      if (typeof n === "number" && Number.isInteger(n) && n >= 1 && n <= 7 && k.length <= 500) capo[k] = n;
  return {
    size: typeof o.size === "number" && o.size >= 12 && o.size <= 48 ? Math.round(o.size) : defaultView.size,
    dark: o.dark === true,
    chords: o.chords !== false,
    capo,
  };
}

export async function bandView(userId: string): Promise<BandView> {
  const [r] = await (await db()).select({ v: users.bandView }).from(users).where(eq(users.id, userId));
  return clean(r?.v);
}

/** Changes what's sent: {size?, dark?, chords?, capo?: {song: n | 0}} (0 removes a song's capo). */
export async function updateBandView(userId: string, patch: Record<string, unknown>): Promise<BandView> {
  await ensureUser(userId);
  const now = await bandView(userId);
  const capo = { ...now.capo };
  if (patch.capo && typeof patch.capo === "object")
    for (const [k, n] of Object.entries(patch.capo as Record<string, unknown>)) {
      if (n === 0 || n === null) delete capo[k];
      else capo[k] = n as number;
    }
  else if (patch.capo !== undefined) throw new TeamError(400, "capo must be an object of song → capo.");
  const next = clean({ ...now, ...patch, capo });
  await (await db()).update(users).set({ bandView: next }).where(eq(users.id, userId));
  return next;
}
