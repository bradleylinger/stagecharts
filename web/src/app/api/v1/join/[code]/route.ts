import { databaseConfigured } from "@/db";
import { fail, ok, tooMany } from "@/lib/api";
import { invitePreview, joinTeam } from "@/lib/teams";
import { signedIn } from "@/lib/v1";

// GET: which team an invite code is for (no sign-in needed). POST: joins it as band. Both are rate-limited per
// address, so codes can't be guessed by brute force.

export async function GET(req: Request, ctx: RouteContext<"/api/v1/join/[code]">) {
  if (tooMany(req, 60, "join")) return fail(429, "Too many tries. Wait an hour and try again.");
  if (!databaseConfigured()) return fail(503, "Accounts aren't open yet.");
  const { code } = await ctx.params;
  try {
    const p = await invitePreview(code);
    return p ? ok(p) : fail(404, "That invite link doesn't work anymore. Ask your leader for a new one.");
  } catch (e) {
    console.error(e);
    return fail(500, "Something went wrong on the server. Try again in a minute.");
  }
}

export async function POST(req: Request, ctx: RouteContext<"/api/v1/join/[code]">) {
  if (tooMany(req, 60, "join")) return fail(429, "Too many tries. Wait an hour and try again.");
  const { code } = await ctx.params;
  return signedIn(async (id) => {
    const r = await joinTeam(code, id);
    return { ...r.detail, joined: r.joined };
  });
}
