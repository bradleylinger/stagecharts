import { body, fail, ok } from "@/lib/api";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import { endGrant, grantPlan, type PlanName } from "@/lib/plans";

// Owners' plan grants, for /admin. POST {"who": email|user ID|team ID, "plan": "leader"|"church", "months": n|null,
// "note"?}: gives a plan. DELETE {"id": "grant:…"}: ends a grant now. Not owners: 404, as if this didn't exist.

async function owner(): Promise<string | Response> {
  const id = accountsConfigured() ? await signedInUserID() : null;
  return isOwner(id) ? id : fail(404, "Not found.");
}

export async function POST(req: Request) {
  const id = await owner();
  if (id instanceof Response) return id;
  const b = await body(req);
  if (!b || typeof b.who !== "string" || typeof b.plan !== "string") return fail(400, "Send {\"who\", \"plan\", \"months\"}.");
  try {
    const months = b.months === null || b.months === undefined ? null : Number(b.months);
    const grant = await grantPlan({ who: b.who, plan: b.plan as PlanName, months, by: id, note: typeof b.note === "string" ? b.note : undefined });
    console.info(`Owner ${id} granted ${b.plan} for ${months ?? "no end"} months (${grant})`);
    return ok({ id: grant }, 201);
  } catch (e) {
    return fail(400, (e as Error).message);
  }
}

export async function DELETE(req: Request) {
  const id = await owner();
  if (id instanceof Response) return id;
  const b = await body(req);
  if (!b || typeof b.id !== "string") return fail(400, "Send {\"id\"}.");
  try {
    await endGrant(b.id);
    console.info(`Owner ${id} ended grant ${b.id}`);
    return ok({ ended: true });
  } catch (e) {
    return fail(400, (e as Error).message);
  }
}
