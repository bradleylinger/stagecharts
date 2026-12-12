import { fail } from "@/lib/api";
import { readPDF } from "@/lib/files";
import { setHasFile } from "@/lib/sets";
import { person, refusal } from "@/lib/v1";

// GET: a PDF chart in this set, for someone on the team. Never cached by shared caches.

export async function GET(_req: Request, ctx: RouteContext<"/api/v1/teams/[team]/sets/[set]/files/[sha]">) {
  const { team, set, sha } = await ctx.params;
  const id = await person();
  if (id instanceof Response) return id;
  try {
    if (!(await setHasFile(team, set, id, sha))) return fail(404, "That PDF isn't in this set.");
    const stream = await readPDF(sha);
    if (!stream) return fail(404, "That PDF hasn't been uploaded yet. Ask your leader to send the set again.");
    return new Response(stream, {
      headers: {
        "content-type": "application/pdf",
        "content-disposition": "inline",
        "cache-control": "private, max-age=3600",
        "x-content-type-options": "nosniff",
      },
    });
  } catch (e) {
    return refusal(e);
  }
}
