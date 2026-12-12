import { body, fail } from "@/lib/api";
import { bandView, updateBandView } from "@/lib/bandview";
import { signedIn } from "@/lib/v1";

// How the person likes charts on the band pages: {size, dark, chords, capo: {song: n}}.
// PATCH sends only what changed; a capo of 0 removes that song's capo.

export async function GET() {
  return signedIn((id) => bandView(id));
}

export async function PATCH(req: Request) {
  const b = await body(req);
  if (!b) return fail(400, "Send the changes as JSON.");
  return signedIn((id) => updateBandView(id, b));
}
