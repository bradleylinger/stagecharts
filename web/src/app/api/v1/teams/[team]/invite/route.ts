import { setInvite } from "@/lib/teams";
import { signedIn } from "@/lib/v1";

// Leaders only. POST: a new invite link (the old one stops working). DELETE: turns the link off.
// Both answer the team, with `invite` holding the new link or null.

export async function POST(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/invite">) {
  const { team } = await ctx.params;
  return signedIn((id) => setInvite(team, id, true));
}

export async function DELETE(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/invite">) {
  const { team } = await ctx.params;
  return signedIn((id) => setInvite(team, id, false));
}
