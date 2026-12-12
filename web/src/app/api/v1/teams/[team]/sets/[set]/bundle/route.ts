import { setBundle } from "@/lib/sets";
import { signedIn } from "@/lib/v1";

// GET: the sent set as the app imports it, for anyone on the team: {format: 1, sentAt, teamId, set: {id, name, date,
// undated, items}, songs: [{fileName, chordPro, tempo?, recordingKey?, partShifts?, notes?, pdf?}]}. Compare sentAt
// with the list's (GET …/sets) to see what's new. PDFs come from GET …/sets/{set}/files/{sha}.

export async function GET(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets/[set]/bundle">) {
  const { team, set } = await ctx.params;
  return signedIn((id) => setBundle(team, set, id));
}
