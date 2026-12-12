import { body, fail } from "@/lib/api";
import { createTeam, teamsOf } from "@/lib/teams";
import { signedIn } from "@/lib/v1";

// GET: the teams the signed-in person is on. POST {"name"}: starts another team, led by them.

export async function GET() {
  return signedIn(async (id) => ({ teams: await teamsOf(id) }));
}

export async function POST(req: Request) {
  const b = await body(req);
  if (!b) return fail(400, "Send the team's name as JSON.");
  return signedIn((id) => createTeam(id, b.name), 201);
}
