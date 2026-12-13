import assert from "node:assert/strict";
import { test } from "node:test";
import type Stripe from "stripe";
import { planFor } from "@/lib/plans";
import { setOwnerSetting } from "@/lib/settings";
import { catalog, setUpStripe, startCheckout, stopRenewing, stripeNotice, syncSubscription, useStripe } from "@/lib/stripe";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

// A stand-in for Stripe that keeps what it's told, so the whole flow runs without the network.
process.env.STRIPE_SECRET_KEY = "sk_test_stand_in";
const now = () => Math.floor(Date.now() / 1000);
type Sub = Partial<Stripe.Subscription> & { id: string; metadata: Record<string, string> };

let made = 0; // shared, so every stand-in hands out new IDs, as Stripe does

function fake() {
  const subs = new Map<string, Sub>();
  const eventsById = new Map<string, unknown>();
  const sessions: Record<string, unknown>[] = [];
  const prices: { id: string; lookup_key: string; product: string }[] = [];
  const hooks: { id: string; url: string; status: string; enabled_events: string[] }[] = [];
  const portals: unknown[] = [];
  const id = (p: string) => `${p}_${++made}`;
  const notFound = () => Object.assign(new Error("No such event"), { statusCode: 404 });
  const s = {
    customers: { create: async () => ({ id: id("cus") }) },
    prices: {
      list: async (q: { lookup_keys: string[] }) => ({ data: prices.filter((p) => q.lookup_keys.includes(p.lookup_key)) }),
      create: async (p: { lookup_key: string; product: string }) => (prices.push({ id: id("price"), lookup_key: p.lookup_key, product: p.product }), prices.at(-1)),
    },
    products: { create: async () => ({ id: id("prod") }) },
    webhookEndpoints: {
      list: async () => ({ data: hooks }),
      create: async (h: { url: string; enabled_events: string[] }) => hooks.push({ id: id("we"), status: "enabled", ...h }),
      update: async () => ({}),
    },
    billingPortal: {
      configurations: { list: async () => ({ data: portals }), create: async (c: unknown) => portals.push(c) },
      sessions: { create: async () => ({ url: "https://billing.stripe.test/p" }) },
    },
    checkout: { sessions: { create: async (p: Record<string, unknown>) => (sessions.push(p), { url: "https://checkout.stripe.test/c" }) } },
    events: {
      retrieve: async (e: string) => {
        if (!eventsById.has(e)) throw notFound();
        return eventsById.get(e);
      },
    },
    subscriptions: {
      retrieve: async (i: string) => subs.get(i),
      update: async (i: string, change: Partial<Sub>) => {
        const sub = { ...subs.get(i)!, ...change } as Sub;
        subs.set(i, sub);
        return sub;
      },
      cancel: async (i: string) => subs.set(i, { ...subs.get(i)!, status: "canceled" }),
      list: (q: { customer: string }) => [...subs.values()].filter((x) => x.customer === q.customer),
    },
  };
  return { s: s as unknown as Stripe, subs, eventsById, sessions, prices, hooks, portals };
}

const sub = (o: Partial<Sub> & { id: string; metadata: Record<string, string> }): Sub => ({
  status: "active",
  customer: "cus_x",
  cancel_at_period_end: false,
  cancel_at: null,
  ended_at: null,
  livemode: false,
  items: { data: [{ current_period_end: now() + 30 * 86_400 }] } as unknown as Stripe.ApiList<Stripe.SubscriptionItem>,
  ...o,
});

test("setting up makes the four prices, the webhook and the billing page once", async () => {
  const f = fake();
  useStripe(f.s);
  const status = await setUpStripe("https://www.example.test");
  assert.deepEqual(status.prices?.map((p) => p.ok), [true, true, true, true]);
  assert.equal(status.webhook, true);
  assert.equal(status.portal, true);
  assert.equal(new Set(f.prices.map((p) => p.product)).size, 2); // Leader and Church team
  await setUpStripe("https://www.example.test");
  assert.equal(f.prices.length, 4);
  assert.equal(f.hooks.length, 1);
  assert.deepEqual(catalog.map((c) => c.cents), [499, 3900, 1499, 14900]);
});

test("a Leader subscription is the buyer's plan until it ends", async () => {
  const f = fake();
  useStripe(f.s);
  await people("sb1");
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  f.subs.set("sub_l", sub({ id: "sub_l", metadata: { userId: "sb1", plan: "leader" } }));
  f.eventsById.set("evt_aaaaaaaa1", { type: "customer.subscription.created", data: { object: { object: "subscription", id: "sub_l" } } });
  assert.equal(await stripeNotice("evt_aaaaaaaa1"), "recorded");
  const p = await planFor("sb1");
  assert.deepEqual([p.name, p.source, p.tier, p.renews], ["leader", "stripe", "leader", true]);

  // Cancelled in the billing page: still theirs until the period ends, but no longer renewing.
  f.subs.set("sub_l", { ...f.subs.get("sub_l")!, cancel_at_period_end: true });
  f.eventsById.set("evt_aaaaaaaa2", { type: "customer.subscription.updated", data: { object: { object: "subscription", id: "sub_l" } } });
  await stripeNotice("evt_aaaaaaaa2");
  assert.equal((await planFor("sb1")).renews, false);
  // Ended.
  f.subs.set("sub_l", { ...f.subs.get("sub_l")!, status: "canceled", ended_at: now() - 5 });
  f.eventsById.set("evt_aaaaaaaa3", { type: "customer.subscription.deleted", data: { object: { object: "subscription", id: "sub_l" } } });
  await stripeNotice("evt_aaaaaaaa3");
  assert.equal((await planFor("sb1")).name, "band");

  // A notice Stripe doesn't know changes nothing; other kinds of notice are ignored.
  await refused(stripeNotice("evt_madeup000"), 400);
  f.eventsById.set("evt_aaaaaaaa4", { type: "invoice.paid", data: { object: { object: "invoice", id: "in_1" } } });
  assert.equal(await stripeNotice("evt_aaaaaaaa4"), "ignored");
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("buying a Church team plan for a new team makes the team once, when the payment goes through", async () => {
  const f = fake();
  useStripe(f.s);
  await people("sc1");
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  const meta = { userId: "sc1", plan: "church", teamName: "Grace Worship" };
  f.subs.set("sub_c", sub({ id: "sub_c", metadata: meta }));
  // The subscription notice can come before checkout's: it waits for checkout's, which makes the team.
  assert.equal(await syncSubscription(f.subs.get("sub_c") as Stripe.Subscription), "skipped");
  assert.equal(await syncSubscription(f.subs.get("sub_c") as Stripe.Subscription, true), "recorded");
  const teamId = f.subs.get("sub_c")!.metadata.teamId;
  assert.ok(teamId);
  assert.equal(await syncSubscription(f.subs.get("sub_c") as Stripe.Subscription, true), "recorded"); // again: same team
  const plan = await planFor("sc1");
  assert.deepEqual([plan.source, plan.tier, plan.team?.name], ["team", "church", "Grace Worship"]);
  const mine = await T.ownTeam("sc1");
  assert.equal(mine.detail.team.id, teamId);
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("checkout: only while on sale (or for owners), never twice, and Church only for teams you lead", async () => {
  const f = fake();
  useStripe(f.s);
  await setUpStripe("https://www.example.test");
  await people("sk1", "sk2");
  await refused(startCheckout("sk1", { plan: "leader", period: "yearly" }, "https://site.test"), 403);
  const { url } = await startCheckout("sk1", { plan: "leader", period: "yearly" }, "https://site.test", true);
  assert.equal(url, "https://checkout.stripe.test/c");
  const s = f.sessions[0] as { mode: string; line_items: { price: string }[]; metadata: Record<string, string>; allow_promotion_codes: boolean };
  assert.equal(s.mode, "subscription");
  assert.equal(s.line_items[0].price, f.prices.find((p) => p.lookup_key === "cues_leader_yearly")!.id);
  assert.deepEqual(s.metadata, { userId: "sk1", plan: "leader" });
  assert.equal(s.allow_promotion_codes, true);

  await setOwnerSetting("plansOnSale", true, "owner");
  const team = await T.createTeam("sk1", "Team K");
  await T.joinTeam(team.invite!.code, "sk2");
  await refused(startCheckout("sk2", { plan: "church", period: "monthly", teamId: team.team.id }, "https://site.test"), 403); // not a leader
  await refused(startCheckout("sk2", { plan: "church", period: "monthly" }, "https://site.test"), 400); // no team named
  await startCheckout("sk1", { plan: "church", period: "monthly", teamId: team.team.id }, "https://site.test");
  assert.deepEqual((f.sessions.at(-1) as { metadata: unknown }).metadata, { userId: "sk1", plan: "church", teamId: team.team.id });

  f.subs.set("sub_k", sub({ id: "sub_k", metadata: { userId: "sk1", plan: "leader" } }));
  await syncSubscription(f.subs.get("sub_k") as Stripe.Subscription);
  await refused(startCheckout("sk1", { plan: "leader", period: "monthly" }, "https://site.test"), 409);
  await setOwnerSetting("plansOnSale", false, "owner");
});

test("deleting an account stops its subscriptions renewing", async () => {
  const f = fake();
  useStripe(f.s);
  await people("sd1");
  assert.equal(await stopRenewing("sd1"), 0); // never bought
  await setUpStripe("https://www.example.test");
  await startCheckout("sd1", { plan: "leader", period: "monthly" }, "https://site.test", true); // makes their customer
  const { db } = await import("@/db");
  const { users } = await import("@/db/schema");
  const { eq } = await import("drizzle-orm");
  const [u] = await (await db()).select().from(users).where(eq(users.id, "sd1"));
  f.subs.set("sub_d", sub({ id: "sub_d", customer: u.stripeCustomerId!, metadata: { userId: "sd1", plan: "leader" } }));
  assert.equal(await stopRenewing("sd1"), 1);
  assert.equal(f.subs.get("sub_d")!.cancel_at_period_end, true);
  assert.equal(await stopRenewing("sd1"), 0);
});
