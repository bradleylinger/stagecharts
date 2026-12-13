import "server-only";
import Stripe from "stripe";
import { and, eq, gt, inArray, isNull, or } from "drizzle-orm";
import { db } from "@/db";
import { entitlements, memberships, teams, users } from "@/db/schema";
import { ensureUser } from "@/lib/account";
import { entitlementByExternalId, recordEntitlement, type PlanName } from "@/lib/plans";
import { ownerSetting } from "@/lib/settings";
import { TeamError, createPaidTeam } from "@/lib/teams";

// Paid plans on the web (and the Mac), through Stripe. The keys come from the Stripe integration on Vercel
// (STRIPE_SECRET_KEY); there is no webhook secret: each notice Stripe sends is fetched back from Stripe by its ID
// before it is believed, and each subscription is read fresh, so notices arriving twice or out of order are harmless.
// A subscription becomes an entitlement row (externalId = the subscription's ID), like App Store purchases.

export const stripeConfigured = () => Boolean(process.env.STRIPE_SECRET_KEY);

let client: Stripe | null = null;
/** The Stripe client. Tests put a stand-in here with `useStripe`. */
export function stripe(): Stripe {
  if (!client) {
    if (!process.env.STRIPE_SECRET_KEY) throw new TeamError(503, "Buying on the website isn't open yet.");
    client = new Stripe(process.env.STRIPE_SECRET_KEY);
  }
  return client;
}
export const useStripe = (s: Stripe | null) => {
  client = s;
};

export type Period = "monthly" | "yearly";

/** The four prices, found by lookup key. Amounts are the approved prices, in cents. */
export const catalog: { plan: PlanName; period: Period; lookupKey: string; cents: number }[] = [
  { plan: "leader", period: "monthly", lookupKey: "cues_leader_monthly", cents: 499 },
  { plan: "leader", period: "yearly", lookupKey: "cues_leader_yearly", cents: 3900 },
  { plan: "church", period: "monthly", lookupKey: "cues_church_monthly", cents: 1499 },
  { plan: "church", period: "yearly", lookupKey: "cues_church_yearly", cents: 14900 },
];
const productName: Record<PlanName, string> = { leader: "Cues Leader", church: "Cues Church team" };

/** The webhook's events. */
const events: Stripe.WebhookEndpointCreateParams.EnabledEvent[] = [
  "checkout.session.completed",
  "customer.subscription.created",
  "customer.subscription.updated",
  "customer.subscription.deleted",
  "customer.subscription.paused",
  "customer.subscription.resumed",
];

export type StripeStatus = {
  configured: boolean;
  mode?: "test" | "live";
  prices?: { lookupKey: string; ok: boolean }[];
  webhook?: boolean;
  portal?: boolean;
};

/** What's set up in Stripe, for the owner page. */
export async function stripeStatus(siteURL: string): Promise<StripeStatus> {
  if (!stripeConfigured()) return { configured: false };
  const s = stripe();
  const mode = process.env.STRIPE_SECRET_KEY!.startsWith("sk_live") || process.env.STRIPE_SECRET_KEY!.startsWith("rk_live") ? "live" : "test";
  const found = await s.prices.list({ lookup_keys: catalog.map((c) => c.lookupKey), active: true, limit: 10 });
  const hooks = await s.webhookEndpoints.list({ limit: 100 });
  const portals = await s.billingPortal.configurations.list({ is_default: true, active: true, limit: 1 });
  return {
    configured: true,
    mode,
    prices: catalog.map((c) => ({ lookupKey: c.lookupKey, ok: found.data.some((p) => p.lookup_key === c.lookupKey) })),
    webhook: hooks.data.some((h) => h.url === webhookURL(siteURL) && h.status === "enabled"),
    portal: portals.data.length > 0,
  };
}

const webhookURL = (siteURL: string) => `${siteURL}/api/stripe/webhook`;

/**
 * Makes what's missing in Stripe, and nothing else: the two products and four prices (by lookup key, so nobody
 * types prices by hand), the webhook pointing here, and the billing portal (cards, invoices, cancelling).
 */
export async function setUpStripe(siteURL: string): Promise<StripeStatus> {
  const s = stripe();
  const found = await s.prices.list({ lookup_keys: catalog.map((c) => c.lookupKey), active: true, limit: 10, expand: ["data.product"] });
  const products: Partial<Record<PlanName, string>> = {};
  for (const p of found.data) {
    const plan = catalog.find((c) => c.lookupKey === p.lookup_key)?.plan;
    if (plan) products[plan] = typeof p.product === "string" ? p.product : p.product.id;
  }
  for (const c of catalog) {
    if (found.data.some((p) => p.lookup_key === c.lookupKey)) continue;
    products[c.plan] ??= (await s.products.create({ name: productName[c.plan], metadata: { plan: c.plan } })).id;
    await s.prices.create({
      product: products[c.plan]!,
      currency: "usd",
      unit_amount: c.cents,
      recurring: { interval: c.period === "monthly" ? "month" : "year" },
      lookup_key: c.lookupKey,
      tax_behavior: "exclusive",
      metadata: { plan: c.plan, period: c.period },
    });
  }
  const hooks = await s.webhookEndpoints.list({ limit: 100 });
  const hook = hooks.data.find((h) => h.url === webhookURL(siteURL));
  if (!hook) await s.webhookEndpoints.create({ url: webhookURL(siteURL), enabled_events: events, description: "Cues plans" });
  else if (hook.status !== "enabled" || events.some((e) => !hook.enabled_events.includes(e)))
    await s.webhookEndpoints.update(hook.id, { enabled_events: events, disabled: false });
  const portals = await s.billingPortal.configurations.list({ is_default: true, active: true, limit: 1 });
  if (!portals.data.length)
    await s.billingPortal.configurations.create({
      business_profile: { headline: "Your Cues plan" },
      default_return_url: `${siteURL}/account#plan`,
      features: {
        customer_update: { enabled: true, allowed_updates: ["email", "address", "name", "tax_id"] },
        invoice_history: { enabled: true },
        payment_method_update: { enabled: true },
        subscription_cancel: { enabled: true, mode: "at_period_end" },
      },
    });
  return stripeStatus(siteURL);
}

/** The person's Stripe customer, made the first time. */
async function customerFor(userId: string): Promise<string> {
  const u = await ensureUser(userId);
  if (u.stripeCustomerId) return u.stripeCustomerId;
  const c = await stripe().customers.create(
    { email: u.email ?? undefined, name: u.name ?? undefined, metadata: { userId } },
    { idempotencyKey: `customer-${userId}` },
  );
  // Two tabs at once: whoever saves first wins, and the other customer is never used.
  await (await db()).update(users).set({ stripeCustomerId: c.id }).where(and(eq(users.id, userId), isNull(users.stripeCustomerId)));
  const [row] = await (await db()).select({ id: users.stripeCustomerId }).from(users).where(eq(users.id, userId));
  return row?.id ?? c.id;
}

export type CheckoutRequest = { plan: PlanName; period: Period; teamId?: string; teamName?: string };

/**
 * Starts buying a plan: a Stripe Checkout page for it. Leader is for the buyer. Church team is for a team the
 * buyer leads, or a new team made when the payment goes through. Answers the page's address.
 */
export async function startCheckout(userId: string, r: CheckoutRequest, origin: string, owner = false): Promise<{ url: string }> {
  if (!owner && !(await ownerSetting("plansOnSale"))) throw new TeamError(403, "Plans aren't on sale yet. Everything is free during the beta.");
  const price = catalog.find((c) => c.plan === r.plan && c.period === r.period);
  if (!price) throw new TeamError(400, "Choose leader or church, monthly or yearly.");
  const d = await db();
  const meta: Record<string, string> = { userId, plan: r.plan };
  if (r.plan === "church") {
    if (r.teamId) {
      const [m] = await d
        .select({ role: memberships.role })
        .from(memberships)
        .where(and(eq(memberships.teamId, r.teamId), eq(memberships.userId, userId)));
      if (m?.role !== "leader") throw new TeamError(403, "Only a team's leaders can buy its Church team plan.");
      const [t] = await d.select({ id: teams.id }).from(teams).where(eq(teams.id, r.teamId));
      if (!t) throw new TeamError(404, "That team doesn't exist anymore.");
      meta.teamId = r.teamId;
    } else {
      const name = (r.teamName ?? "").trim();
      if (!name || name.length > 80) throw new TeamError(400, "Name the team the plan is for (up to 80 characters).");
      meta.teamName = name;
    }
  }
  // Buying the same plan twice is almost always a mistake: send them to change the one they have.
  const already = await d
    .select({ id: entitlements.id })
    .from(entitlements)
    .where(
      and(
        r.plan === "church" && meta.teamId ? eq(entitlements.teamId, meta.teamId) : eq(entitlements.userId, userId),
        eq(entitlements.plan, r.plan),
        inArray(entitlements.status, ["active", "trialing", "past_due"]),
        or(isNull(entitlements.endsAt), gt(entitlements.endsAt, new Date())),
      ),
    )
    .limit(1);
  if (already[0])
    throw new TeamError(
      409,
      r.plan === "church" && meta.teamId ? "That team already has the Church team plan." : "You already have this plan. Change it from your account page.",
    );
  const prices = await stripe().prices.list({ lookup_keys: [price.lookupKey], active: true, limit: 1 });
  if (!prices.data[0]) throw new TeamError(503, "Buying isn't set up yet. Try again later.");
  const tax = await ownerSetting("stripeTax");
  const session = await stripe().checkout.sessions.create({
    mode: "subscription",
    customer: await customerFor(userId),
    client_reference_id: userId,
    line_items: [{ price: prices.data[0].id, quantity: 1 }],
    metadata: meta,
    subscription_data: { metadata: meta },
    allow_promotion_codes: true,
    automatic_tax: { enabled: tax },
    ...(tax ? { customer_update: { address: "auto" as const, name: "auto" as const } } : {}),
    success_url: `${origin}/account?bought=1#plan`,
    cancel_url: `${origin}/account/buy`,
  });
  if (!session.url) throw new Error("Stripe gave no checkout address.");
  return { url: session.url };
}

/** Stripe's page for changing cards, seeing invoices and cancelling. */
export async function billingPortal(userId: string, origin: string): Promise<{ url: string }> {
  const u = await ensureUser(userId);
  if (!u.stripeCustomerId) throw new TeamError(404, "You haven't bought anything on the website.");
  const s = await stripe().billingPortal.sessions.create({ customer: u.stripeCustomerId, return_url: `${origin}/account#plan` });
  return { url: s.url };
}

/** When the subscription's paid time runs out: the latest end among its items. */
function periodEnd(sub: Stripe.Subscription): Date | null {
  const ends = sub.items.data.map((i) => i.current_period_end).filter((n) => typeof n === "number");
  if (sub.ended_at) return new Date(sub.ended_at * 1000);
  if (sub.cancel_at) return new Date(sub.cancel_at * 1000);
  return ends.length ? new Date(Math.max(...ends) * 1000) : null;
}

/**
 * Records a subscription as a plan. Called with a subscription just read from Stripe. `checkout` is set for the
 * checkout-finished notice, the one place a new team gets made.
 */
export async function syncSubscription(sub: Stripe.Subscription, checkout = false): Promise<"recorded" | "skipped"> {
  const m = sub.metadata ?? {};
  const plan = m.plan === "church" ? "church" : m.plan === "leader" ? "leader" : null;
  const userId = m.userId;
  if (!plan || !userId) return "skipped"; // not one of ours
  let teamId: string | null = plan === "church" ? (m.teamId ?? null) : null;
  if (plan === "church" && !teamId) {
    teamId = (await entitlementByExternalId(sub.id))?.teamId ?? null;
    if (!teamId) {
      if (!checkout || !m.teamName) return "skipped"; // the checkout notice makes the team
      const [u] = await (await db()).select({ id: users.id }).from(users).where(eq(users.id, userId));
      if (!u) return "skipped"; // the buyer deleted their account
      teamId = await createPaidTeam(userId, m.teamName);
      await stripe().subscriptions.update(sub.id, { metadata: { ...m, teamId } });
    }
  }
  if (plan === "leader") {
    const [u] = await (await db()).select({ id: users.id }).from(users).where(eq(users.id, userId));
    if (!u) return "skipped";
  } else {
    const [t] = await (await db()).select({ id: teams.id }).from(teams).where(eq(teams.id, teamId!));
    if (!t) return "skipped"; // the team was deleted
  }
  await recordEntitlement({
    userId: plan === "leader" ? userId : null,
    teamId: plan === "church" ? teamId : null,
    plan,
    source: "stripe",
    externalId: sub.id,
    status: sub.status,
    endsAt: periodEnd(sub),
    renews: sub.status !== "canceled" && !sub.cancel_at_period_end && !sub.cancel_at,
    detail: { customer: typeof sub.customer === "string" ? sub.customer : sub.customer.id, buyer: userId, livemode: sub.livemode },
  });
  return "recorded";
}

/** A notice from Stripe, by its event ID: fetched back from Stripe, so a made-up notice does nothing. */
export async function stripeNotice(eventId: string): Promise<string> {
  const s = stripe();
  let event: Stripe.Event;
  try {
    event = await s.events.retrieve(eventId);
  } catch (e) {
    if ((e as { statusCode?: number }).statusCode === 404) throw new TeamError(400, "Stripe doesn't know that event.");
    throw e;
  }
  const subId = (() => {
    const o = event.data.object as { object?: string; id?: string; subscription?: string | { id: string } | null };
    if (o.object === "subscription") return o.id ?? null;
    if (o.object === "checkout.session") return typeof o.subscription === "string" ? o.subscription : (o.subscription?.id ?? null);
    return null;
  })();
  if (!subId || !events.includes(event.type as (typeof events)[number])) return "ignored";
  const sub = await s.subscriptions.retrieve(subId);
  return syncSubscription(sub, event.type === "checkout.session.completed");
}

/**
 * When someone deletes their account: their subscriptions stop renewing. What they paid for runs out at the end
 * of its period (a team's Church plan stays with the team until then), and nobody is charged again.
 */
export async function stopRenewing(userId: string): Promise<number> {
  if (!stripeConfigured()) return 0;
  const [u] = await (await db()).select({ c: users.stripeCustomerId }).from(users).where(eq(users.id, userId));
  if (!u?.c) return 0;
  const s = stripe();
  let n = 0;
  for await (const sub of s.subscriptions.list({ customer: u.c, status: "all", limit: 100 })) {
    if (["canceled", "incomplete_expired"].includes(sub.status) || sub.cancel_at_period_end) continue;
    if (sub.status === "incomplete") await s.subscriptions.cancel(sub.id);
    else await s.subscriptions.update(sub.id, { cancel_at_period_end: true });
    n++;
  }
  return n;
}
