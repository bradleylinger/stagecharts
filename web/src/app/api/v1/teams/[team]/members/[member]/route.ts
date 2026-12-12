import { body, fail } from "@/lib/api";
import { removeMember, setRole } from "@/lib/teams";
import { signedIn } from "@/lib/v1";

// PATCH {"role"}: a leader changes someone's role. DELETE: a leader removes someone, or a person leaves (their own
// ID). Answers {"removed": true, "teamDeleted": bool}; the last person to leave deletes the team.

export async function PATCH(req: Request, ctx: RouteContext<"/api/v1/teams/[team]/members/[member]">) {
  const { team, member } = await ctx.params;
  const b = await body(req);
  if (!b) return fail(400, "Send the new role as JSON.");
  return signedIn((id) => setRole(team, id, member, b.role));
}

export async function DELETE(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/members/[member]">) {
  const { team, member } = await ctx.params;
  return signedIn(async (id) => ({ removed: true, ...(await removeMember(team, id, member === "me" ? id : member)) }));
}
