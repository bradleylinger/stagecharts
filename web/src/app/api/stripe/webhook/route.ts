import { stripeConfigured, stripeNotice } from "@/lib/stripe";
import { TeamError } from "@/lib/teams";

// Stripe's notices about subscriptions (set up from the owner page). Only the event's ID is used: the event and its
// subscription are fetched back from Stripe, so a forged notice changes nothing. Stripe retries anything but a 2xx:
// one we couldn't record (Stripe or the database was down) gets 500 and comes again later.

export async function POST(req: Request) {
  if (!stripeConfigured()) return new Response("Not set up.", { status: 503 });
  let id: unknown;
  try {
    id = ((await req.json()) as { id?: unknown }).id;
  } catch {
    return new Response("Expected JSON.", { status: 400 });
  }
  if (typeof id !== "string" || !/^evt_[A-Za-z0-9]{8,64}$/.test(id)) return new Response("Expected an event.", { status: 400 });
  try {
    console.log(`Stripe notice ${id}: ${await stripeNotice(id)}`);
    return new Response(null, { status: 200 });
  } catch (e) {
    if (e instanceof TeamError && e.status === 400) return new Response(e.message, { status: 400 });
    console.error(`Stripe notice ${id} not recorded`, e);
    return new Response("Try again later.", { status: 500 });
  }
}
