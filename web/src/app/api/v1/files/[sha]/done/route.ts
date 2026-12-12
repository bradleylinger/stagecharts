import { body, fail } from "@/lib/api";
import { finishUpload } from "@/lib/audio";
import { signedIn } from "@/lib/v1";

// POST {"uploadId": "…"}: the practice track named by this SHA-256 has been PUT to the address /upload gave. The
// site reads it back and checks the hash before the band can hear it. Answers {"stored": true}, or
// {"stored": false} when the website already had it. 400 means it didn't arrive whole: upload it again.

// Reading back a long WAV to check it takes a while.
export const maxDuration = 300;

export async function POST(req: Request, ctx: RouteContext<"/api/v1/files/[sha]/done">) {
  const { sha } = await ctx.params;
  if (!/^[0-9a-f]{64}$/.test(sha)) return fail(400, "The address must name the track's SHA-256, in lowercase hex.");
  const b = await body(req);
  if (!b || typeof b.uploadId !== "string") return fail(400, "Send {\"uploadId\": \"…\"} from the upload step.");
  return signedIn((id) => finishUpload(id, sha, b.uploadId as string));
}
