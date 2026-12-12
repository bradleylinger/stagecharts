import { teamSets } from "@/lib/sets";
import { signedIn } from "@/lib/v1";

// GET: the sets sent to this team, newest service day first: {sets: [{id, teamId, name, day, songCount, sentAt, url}]}.

export async function GET(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets">) {
  const { team } = await ctx.params;
  return signedIn(async (id) => ({ sets: await teamSets(team, id) }));
}
