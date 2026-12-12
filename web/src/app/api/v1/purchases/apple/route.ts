import { body, fail } from "@/lib/api";
import { claimAppStorePurchase } from "@/lib/appstore";
import { signedIn } from "@/lib/v1";

// POST {"signedTransaction": "<StoreKit 2 transaction JWS>", "teamId"?: "…"}: after a purchase or restore on iPad or
// iPhone. The site checks Apple's signature and records the plan: Leader for the buyer, Church team for the team
// named (the buyer must lead it) or else the buyer. Buy with appAccountToken set to the account's appAccountToken
// from GET /api/v1/me. Answers {"plan": "leader"|"church", "status": "active"|"expired"|"refunded"}; then GET /me
// for the plan as a whole.

export async function POST(req: Request) {
  const b = await body(req);
  if (!b || typeof b.signedTransaction !== "string") return fail(400, "Send {\"signedTransaction\": \"…\"} from StoreKit.");
  const team = typeof b.teamId === "string" ? b.teamId : null;
  return signedIn((id) => claimAppStorePurchase(id, b.signedTransaction as string, team));
}
