import assert from "node:assert/strict";
import { createPrivateKey, sign, X509Certificate } from "node:crypto";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { account } from "@/lib/account";
import { appStoreNotification, claimAppStorePurchase, planOfProduct, readAppStoreJWS, trustRootForTests } from "@/lib/appstore";
import { planFor } from "@/lib/plans";
import { setOwnerSetting } from "@/lib/settings";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

// A made-up chain shaped like Apple's (same extensions), so the whole check runs without Apple.
const chain = JSON.parse(readFileSync(path.join(__dirname, "fixtures/fake-appstore-chain.json"), "utf8"));
const der = (pem: string) => new X509Certificate(pem).raw.toString("base64");
const x5c = [der(chain.leaf), der(chain.intermediate), der(chain.root)];
const enc = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64url");

function jws(payload: object, opts: { x5c?: string[]; key?: string } = {}) {
  const head = enc({ alg: "ES256", x5c: opts.x5c ?? x5c });
  const body = enc(payload);
  const sig = sign("sha256", Buffer.from(`${head}.${body}`), { key: createPrivateKey(opts.key ?? chain.leafKey), dsaEncoding: "ieee-p1363" });
  return `${head}.${body}.${sig.toString("base64url")}`;
}

const day = 86_400_000;
const tx = (o: Partial<Record<string, unknown>> = {}) =>
  jws({
    bundleId: "com.bradlinger.stagecharts",
    productId: "cues.leader.monthly",
    transactionId: "1000",
    originalTransactionId: "1000",
    expiresDate: Date.now() + 30 * day,
    environment: "Production",
    signedDate: Date.now(),
    ...o,
  });

test("only App Store signatures are believed", () => {
  // Apple's real root is trusted by default, so the made-up chain is refused…
  assert.throws(() => readAppStoreJWS(tx()), /not Apple's root/);
  trustRootForTests(chain.root);
  // …and once trusted for the test, a good signature reads, and anything tampered with doesn't.
  assert.equal(readAppStoreJWS<{ productId: string }>(tx()).productId, "cues.leader.monthly");
  const [h, , s] = tx().split(".");
  assert.throws(() => readAppStoreJWS(`${h}.${enc({ productId: "cues.church.yearly" })}.${s}`), /bad signature/);
  assert.throws(() => readAppStoreJWS(jws({}, { x5c: [x5c[1], x5c[1], x5c[2]] })), /broken chain|App Store/);
  assert.throws(() => readAppStoreJWS(jws({}, { x5c: x5c.slice(0, 2) })), /unexpected header/);
  assert.throws(() => readAppStoreJWS("nope"), /not a JWS/);
});

test("product IDs name the plan", () => {
  assert.equal(planOfProduct("cues.leader.monthly"), "leader");
  assert.equal(planOfProduct("cues.church.yearly"), "church");
  assert.equal(planOfProduct("cues.tips.small"), null);
  assert.equal(planOfProduct("cues.leadership"), null);
});

test("a purchase from the app, then Apple's renewals, refunds and cancellations", async () => {
  trustRootForTests(chain.root);
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  await people("buyer", "other");
  const token = (await account("buyer")).user.appAccountToken;
  assert.match(token, /^[0-9a-f-]{36}$/);

  await refused(claimAppStorePurchase("buyer", tx({ bundleId: "com.example.other" })), 400);
  await refused(claimAppStorePurchase("buyer", tx({ appAccountToken: (await account("other")).user.appAccountToken })), 409);
  await refused(claimAppStorePurchase("buyer", "garbage"), 400);
  await refused(claimAppStorePurchase("buyer", tx({ environment: "Sandbox" })), 402); // free test purchases don't count…
  await setOwnerSetting("testPurchases", true, "owner"); // …unless owners turn them on for testing
  assert.equal((await claimAppStorePurchase("other", tx({ environment: "Sandbox", originalTransactionId: "sbx" }))).status, "active");
  await setOwnerSetting("testPurchases", false, "owner");
  await refused(claimAppStorePurchase("buyer", tx({ originalTransactionId: "lifetime", expiresDate: undefined })), 400);
  const captured = tx({ appAccountToken: token, signedDate: Date.now() - 60_000 }); // an old copy, kept by the buyer

  assert.deepEqual(await claimAppStorePurchase("buyer", tx({ appAccountToken: token })), { plan: "leader", status: "active" });
  assert.equal((await planFor("buyer")).source, "apple");
  // Someone else holding a copy can't take it over.
  await refused(claimAppStorePurchase("other", tx()), 409);

  // Apple says renewal is off: still Leader until the period ends.
  const note = (type: string, t: string, renew?: number, subtype?: string) =>
    jws({
      notificationType: type,
      subtype,
      signedDate: Date.now(),
      data: { bundleId: "com.bradlinger.stagecharts", signedTransactionInfo: t, ...(renew === undefined ? {} : { signedRenewalInfo: jws({ autoRenewStatus: renew }) }) },
    });
  assert.equal(await appStoreNotification(note("DID_CHANGE_RENEWAL_STATUS", tx({ appAccountToken: token }), 0, "AUTO_RENEW_DISABLED")), "DID_CHANGE_RENEWAL_STATUS/AUTO_RENEW_DISABLED: updated");
  const p = await planFor("buyer");
  assert.equal(p.name, "leader");
  assert.equal(p.renews, false);

  // A refund ends it, and replaying the old copy afterwards doesn't bring it back.
  await appStoreNotification(note("REFUND", tx({ appAccountToken: token, revocationDate: Date.now() })));
  assert.equal((await claimAppStorePurchase("buyer", captured)).status, "refunded");
  assert.equal((await planFor("buyer")).name, "band");

  // A purchase Apple reports before the app does is filed under the account its token names.
  assert.equal(await appStoreNotification(note("SUBSCRIBED", tx({ appAccountToken: token, originalTransactionId: "2000", transactionId: "2000" }), 1)), "SUBSCRIBED: recorded");
  assert.equal((await planFor("buyer")).name, "leader");
  assert.equal(await appStoreNotification(note("SUBSCRIBED", tx({ originalTransactionId: "3000" }))), "SUBSCRIBED: no account yet");
  assert.equal(await appStoreNotification(note("TEST", tx(), undefined).replace(/\.[^.]+$/, ".AAAA")).catch((e) => e.constructor.name), "NotFromApple");
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("a Church team plan bought in the app goes on a team its buyer leads", async () => {
  trustRootForTests(chain.root);
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
  await people("chlead", "chband");
  const team = await T.createTeam("chlead", "Church");
  await T.joinTeam(team.invite!.code, "chband");
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  const church = (o: object = {}) => tx({ productId: "cues.church.yearly", originalTransactionId: "4000", ...o });
  await refused(claimAppStorePurchase("chband", church(), team.team.id), 403);
  await claimAppStorePurchase("chlead", church(), team.team.id);
  const p = await planFor("chlead");
  assert.equal(p.source, "team");
  assert.equal(p.team?.id, team.team.id);
  assert.equal((await planFor("chband")).name, "band");
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});
