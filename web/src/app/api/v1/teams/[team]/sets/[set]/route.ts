import { largeBody } from "@/lib/api";
import { bandSet, deleteSet, mayPutSet, putSet } from "@/lib/sets";
import { person, refusal, signedIn } from "@/lib/v1";
import { ok } from "@/lib/api";

// Send to band. PUT: the band copy of the set (SetBundle format 1 plus `web`, see src/lib/sets.ts), replacing any
// earlier send of the same set; answers the set's summary with the band page's `url`. Leaders only.
// GET: the set as the band pages show it. DELETE: takes it off the team (leaders only).

export async function PUT(req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets/[set]">) {
  const { team, set } = await ctx.params;
  const id = await person();
  if (id instanceof Response) return id;
  try {
    // Only a sender's body is read, so nobody else can make the server unpack a large upload.
    await mayPutSet(team, id);
    const b = await largeBody(req);
    if (b instanceof Response) return b;
    return ok(await putSet(team, set, id, b));
  } catch (e) {
    return refusal(e);
  }
}

export async function GET(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets/[set]">) {
  const { team, set } = await ctx.params;
  return signedIn((id) => bandSet(team, set, id));
}

export async function DELETE(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets/[set]">) {
  const { team, set } = await ctx.params;
  return signedIn(async (id) => {
    await deleteSet(team, set, id);
    return { deleted: true };
  });
}
