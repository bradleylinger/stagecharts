import { body, fail, tooMany } from "@/lib/api";
import { isOwner } from "@/lib/owners";
import { startCheckout, type Period } from "@/lib/stripe";
import type { PlanName } from "@/lib/plans";
import { signedIn } from "@/lib/v1";

// POST {"plan": "leader"|"church", "period": "monthly"|"yearly", "teamId"?: "…", "teamName"?: "…"}: starts buying a
// plan on the website. Church team needs teamId (a team the buyer leads) or teamName (a new team, made when the
// payment goes through). Answers {"url"}: Stripe's checkout page; open it. 403 while plans aren't on sale, 409 when
// they (or the team) already have that plan.

export async function POST(req: Request) {
  if (tooMany(req, 30, "checkout")) return fail(429, "Too many tries. Wait a few minutes.");
  const b = await body(req);
  if (!b || (b.plan !== "leader" && b.plan !== "church") || (b.period !== "monthly" && b.period !== "yearly"))
    return fail(400, "Send {\"plan\": \"leader\" or \"church\", \"period\": \"monthly\" or \"yearly\"}.");
  const origin = new URL(req.url).origin;
  return signedIn((id) =>
    startCheckout(
      id,
      {
        plan: b.plan as PlanName,
        period: b.period as Period,
        teamId: typeof b.teamId === "string" && b.teamId ? b.teamId : undefined,
        teamName: typeof b.teamName === "string" ? b.teamName : undefined,
      },
      origin,
      isOwner(id),
    ),
  );
}
