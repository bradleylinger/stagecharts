import { fail } from "@/lib/api";
import { maxUpload, storePDF } from "@/lib/files";
import { person, refusal } from "@/lib/v1";
import { ok } from "@/lib/api";

// PUT: a PDF's bytes (Content-Type: application/pdf), named by its SHA-256 in the address. Up to 4 MB, leaders only.
// Answers {"stored": true}, or {"stored": false} when the website already had it.

export async function PUT(req: Request, ctx: RouteContext<"/api/v1/files/[sha]">) {
  const { sha } = await ctx.params;
  if (!/^[0-9a-f]{64}$/.test(sha)) return fail(400, "The address must end in the PDF's SHA-256, in lowercase hex.");
  const id = await person();
  if (id instanceof Response) return id;
  if (Number(req.headers.get("content-length") ?? 0) > maxUpload) return fail(413, "That PDF is over 4 MB. Make it smaller and send the set again.");
  try {
    return ok(await storePDF(id, sha, new Uint8Array(await req.arrayBuffer())));
  } catch (e) {
    return refusal(e);
  }
}
