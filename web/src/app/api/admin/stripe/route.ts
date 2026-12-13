import { fail, ok } from "@/lib/api";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { brand } from "@/lib/brand";
import { isOwner } from "@/lib/owners";
import { setUpStripe, stripeConfigured, stripeStatus } from "@/lib/stripe";

// For /admin. GET: what's set up in Stripe. POST: make what's missing (prices, webhook, billing portal). Not owners: 404.

async function owner(): Promise<string | Response> {
  const id = accountsConfigured() ? await signedInUserID() : null;
  return isOwner(id) ? id : fail(404, "Not found.");
}

export async function GET() {
  const id = await owner();
  if (id instanceof Response) return id;
  try {
    return ok(await stripeStatus(brand.wwwURL));
  } catch (e) {
    console.error(e);
    return fail(502, "Couldn't reach Stripe.");
  }
}

export async function POST() {
  const id = await owner();
  if (id instanceof Response) return id;
  if (!stripeConfigured()) return fail(503, "Stripe isn't connected to this project.");
  try {
    const status = await setUpStripe(brand.wwwURL);
    console.info(`Owner ${id} set up Stripe`);
    return ok(status);
  } catch (e) {
    console.error(e);
    return fail(502, `Stripe said: ${(e as Error).message}`);
  }
}
