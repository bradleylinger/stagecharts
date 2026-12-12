import { body, fail, tooMany } from "@/lib/api";
import { planUpload } from "@/lib/audio";
import { signedIn } from "@/lib/v1";

// POST {"size": bytes, "type": "audio/mp4"}: where to upload a practice track named by its SHA-256 (too big to send
// through the site). Answers {"stored": true} when the website already has it, or
// {"stored": false, "uploadId", "method": "PUT", "url", "headers", "expiresAt"}: PUT the bytes to url with exactly
// those headers before expiresAt (two hours), then POST /api/v1/files/{sha}/done {"uploadId"}.
// Types: audio/mp4 (m4a), audio/aac, audio/mpeg (mp3), audio/wav, audio/flac. Up to 300 MB.

export async function POST(req: Request, ctx: RouteContext<"/api/v1/files/[sha]/upload">) {
  const { sha } = await ctx.params;
  if (!/^[0-9a-f]{64}$/.test(sha)) return fail(400, "The address must name the track's SHA-256, in lowercase hex.");
  if (tooMany(req, 600, "uploads")) return fail(429, "Too many uploads at once. Wait a few minutes and send the set again.");
  const b = await body(req);
  if (!b || typeof b.size !== "number" || typeof b.type !== "string") return fail(400, "Send {\"size\": bytes, \"type\": \"audio/mp4\"}.");
  return signedIn((id) => planUpload(id, sha, b.size as number, b.type as string));
}
