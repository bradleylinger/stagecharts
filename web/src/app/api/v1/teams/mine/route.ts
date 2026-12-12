import { ok } from "@/lib/api";
import { ownTeam } from "@/lib/teams";
import { person, refusal } from "@/lib/v1";

// POST: the person's own team with its invite link, made on first use. This is what Invite band calls.
// 201 when it was just made, 200 when it already existed.

export async function POST() {
  const id = await person();
  if (id instanceof Response) return id;
  try {
    const { detail, created } = await ownTeam(id);
    return ok(detail, created ? 201 : 200);
  } catch (e) {
    return refusal(e);
  }
}
