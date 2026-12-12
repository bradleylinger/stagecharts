import { body, fail } from "@/lib/api";
import { deleteTeam, renameTeam, teamDetail } from "@/lib/teams";
import { signedIn } from "@/lib/v1";

// GET: the team, its members and (for leaders) its invite link. PATCH {"name"}: renames it. DELETE: deletes it.

export async function GET(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]">) {
  const { team } = await ctx.params;
  return signedIn((id) => teamDetail(team, id));
}

export async function PATCH(req: Request, ctx: RouteContext<"/api/v1/teams/[team]">) {
  const { team } = await ctx.params;
  const b = await body(req);
  if (!b) return fail(400, "Send the team's new name as JSON.");
  return signedIn((id) => renameTeam(team, id, b.name));
}

export async function DELETE(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]">) {
  const { team } = await ctx.params;
  return signedIn(async (id) => {
    await deleteTeam(team, id);
    return { deleted: true };
  });
}
