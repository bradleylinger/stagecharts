import { billingPortal } from "@/lib/stripe";
import { signedIn } from "@/lib/v1";

// POST: Stripe's page for the plan bought on the website: cards, invoices, cancelling. Answers {"url"}; open it.
// 404 when they've never bought on the website (App Store plans are changed in the iPad or iPhone's Settings).

export async function POST(req: Request) {
  const origin = new URL(req.url).origin;
  return signedIn((id) => billingPortal(id, origin));
}
