import "server-only";
import { X509Certificate, verify } from "node:crypto";
import { and, eq } from "drizzle-orm";
import { db } from "@/db";
import { memberships, users } from "@/db/schema";
import { appleIDs } from "@/lib/apple";
import { entitlementByExternalId, recordEntitlement, type PlanName } from "@/lib/plans";
import { ownerSetting } from "@/lib/settings";
import { TeamError } from "@/lib/teams";

// App Store purchases (iPad and iPhone, StoreKit 2). Apple signs every transaction and notification as a JWS whose
// header carries the certificate chain; it's trusted only if the chain ends in Apple Root CA - G3, below, and the
// leaf and intermediate are Apple's App Store receipt certificates. No App Store key is needed for this.
//   POST /api/v1/purchases/apple: the app sends a transaction right after a purchase or restore.
//   POST /api/apple/store-notifications: Apple's App Store Server Notifications v2 (renewals, refunds, expiry).

/** Apple Root CA - G3, from https://www.apple.com/certificateauthority/ (SHA-256 63:34:3A:BF:…:3E:91:79). */
const appleRootG3 =
  "MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwSQXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQL" +
  "DB1BcHBsZSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcNMTQwNDMw" +
  "MTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBSb290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRp" +
  "ZmljYXRpb24gQXV0aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IA" +
  "BJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtfTjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqX" +
  "l5dvMVztK517IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySrMA8GA1UdEwEB/wQFMAMBAf8w" +
  "DgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gAMGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWT" +
  "xnS4at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM6BgD56KyKA==";

let root = new X509Certificate(Buffer.from(appleRootG3, "base64"));

/** Tests sign with a made-up chain; this trusts its root instead of Apple's. Refused in production. */
export function trustRootForTests(pem: string) {
  if (process.env.NODE_ENV === "production") throw new Error("Only in tests.");
  root = new X509Certificate(pem);
}
const leafOID = "1.2.840.113635.100.6.11.1";
const intermediateOID = "1.2.840.113635.100.6.2.1";

const b64url = (s: string) => Buffer.from(s, "base64url");

/** Whether a certificate carries the extension Apple puts on App Store signing certificates. */
function hasExtension(cert: X509Certificate, oid: string): boolean {
  // Node doesn't list extensions; the OID's DER encoding appears in the certificate when it has it.
  const parts = oid.split(".").map(Number);
  const bytes = [parts[0] * 40 + parts[1]];
  for (const n of parts.slice(2)) {
    const enc = [n & 0x7f];
    for (let v = n >> 7; v > 0; v >>= 7) enc.unshift((v & 0x7f) | 0x80);
    bytes.push(...enc);
  }
  return cert.raw.includes(Buffer.from([0x06, bytes.length, ...bytes]));
}

/** An App Store signature that doesn't check out. */
export class NotFromApple extends Error {}

/** Verifies an App Store JWS and returns its payload, or throws NotFromApple. */
export function readAppStoreJWS<T = Record<string, unknown>>(jws: string, now = Date.now()): T {
  try {
    return readJWS<T>(jws, now);
  } catch (e) {
    throw new NotFromApple(e instanceof Error ? e.message : String(e));
  }
}

function readJWS<T>(jws: string, now: number): T {
  const [h, p, s] = jws.split(".");
  if (!h || !p || !s) throw new Error("not a JWS");
  const header = JSON.parse(b64url(h).toString("utf8")) as { alg?: string; x5c?: string[] };
  if (header.alg !== "ES256" || !Array.isArray(header.x5c) || header.x5c.length !== 3) throw new Error("unexpected header");
  const [leaf, middle, top] = header.x5c.map((c) => new X509Certificate(Buffer.from(c, "base64")));
  if (!top.raw.equals(root.raw)) throw new Error("not Apple's root");
  if (!middle.verify(root.publicKey) || !leaf.verify(middle.publicKey)) throw new Error("broken chain");
  if (!middle.ca || leaf.ca || leaf.publicKey.asymmetricKeyType !== "ec") throw new Error("unexpected certificate");
  if (!hasExtension(leaf, leafOID) || !hasExtension(middle, intermediateOID)) throw new Error("not an App Store certificate");
  const payload = JSON.parse(b64url(p).toString("utf8")) as T & { signedDate?: number };
  const at = typeof payload.signedDate === "number" ? payload.signedDate : now;
  for (const c of [leaf, middle]) {
    const from = Date.parse(c.validFrom);
    const to = Date.parse(c.validTo);
    if (!Number.isFinite(from) || !Number.isFinite(to) || at < from || at > to) throw new Error("certificate out of date");
  }
  const ok = verify("sha256", Buffer.from(`${h}.${p}`), { key: leaf.publicKey, dsaEncoding: "ieee-p1363" }, b64url(s));
  if (!ok) throw new Error("bad signature");
  return payload;
}

/** A decoded App Store transaction (JWSTransactionDecodedPayload), the fields we use. */
export type AppStoreTransaction = {
  bundleId: string;
  productId: string;
  transactionId: string;
  originalTransactionId: string;
  appAccountToken?: string;
  expiresDate?: number;
  revocationDate?: number;
  environment?: "Sandbox" | "Production" | string;
  type?: string;
  signedDate?: number;
};

/** Which plan a product gives: product IDs name it (cues.leader.monthly, cues.church.yearly …). */
export function planOfProduct(productId: string): PlanName | null {
  if (/(^|\.)church(\.|$)/i.test(productId)) return "church";
  if (/(^|\.)leader(\.|$)/i.test(productId)) return "leader";
  return null;
}

function statusOf(t: AppStoreTransaction, now = Date.now()) {
  if (t.revocationDate) return "refunded";
  if (t.expiresDate && t.expiresDate < now) return "expired";
  return "active";
}

/** Whether a transaction should count: real purchases always, free test purchases only when owners allow them. */
export async function countsAsPurchase(t: AppStoreTransaction): Promise<boolean> {
  return t.environment === "Production" || (await ownerSetting("testPurchases"));
}

/**
 * Records (or updates) the plan a verified transaction gives. `renews` from the renewal info when known. A transaction
 * signed before the one already recorded is ignored, so an old copy can't undo a refund or a later change, and
 * Apple's notifications can arrive in any order.
 */
export async function recordAppStoreTransaction(t: AppStoreTransaction, owner: { userId?: string; teamId?: string }, renewsNow?: boolean) {
  const plan = planOfProduct(t.productId);
  if (!plan) throw new TeamError(400, "That product isn't a Cues plan.");
  if (!t.expiresDate) throw new TeamError(400, "That purchase isn't a Cues subscription.");
  const had = await entitlementByExternalId(`apple:${t.originalTransactionId}`);
  const hadSigned = Number((had?.detail as { signedDate?: number } | null)?.signedDate ?? 0);
  if (had && (t.signedDate ?? 0) < hadSigned) return { plan: had.plan, status: had.status };
  // Only Apple's renewal info says whether it renews; a purchase the app reports keeps what Apple last said.
  const renews = renewsNow ?? (had ? had.renews === 1 : true);
  await recordEntitlement({
    userId: owner.teamId ? null : owner.userId,
    teamId: owner.teamId ?? null,
    plan,
    source: "apple",
    externalId: `apple:${t.originalTransactionId}`,
    status: statusOf(t),
    endsAt: t.expiresDate ? new Date(t.expiresDate) : null,
    renews: renews && !t.revocationDate,
    detail: {
      productId: t.productId,
      environment: t.environment ?? null,
      transactionId: t.transactionId,
      signedDate: t.signedDate ?? 0,
      boughtBy: owner.userId ?? (had?.detail as { boughtBy?: string } | null)?.boughtBy ?? null,
    },
  });
  return { plan, status: statusOf(t) };
}

/**
 * A purchase the app sends: {"signedTransaction": "<JWS>", "teamId"?: "…"}. A Church team plan goes to the team
 * named (which the buyer must lead); otherwise to the buyer. The transaction must be for this app and carry the
 * buyer's appAccountToken (from GET /api/v1/me), when it carries one.
 */
export async function claimAppStorePurchase(userId: string, signed: string, teamId?: string | null) {
  let t: AppStoreTransaction;
  try {
    t = readAppStoreJWS<AppStoreTransaction>(signed);
  } catch {
    throw new TeamError(400, "That purchase couldn't be checked with Apple. Try Restore purchases.");
  }
  if (t.bundleId !== appleIDs().app) throw new TeamError(400, "That purchase is for another app.");
  if (!(await countsAsPurchase(t))) throw new TeamError(402, "That was a test purchase (TestFlight or sandbox), so it doesn't give a plan.");
  const d = await db();
  const [u] = await d.select({ token: users.appAccountToken }).from(users).where(eq(users.id, userId));
  if (!u) throw new TeamError(404, "Sign in again, then restore purchases.");
  if (t.appAccountToken && t.appAccountToken.toLowerCase() !== u.token) throw new TeamError(409, "That purchase belongs to another Cues account.");
  const leads = async (team: string) => {
    const [m] = await d
      .select({ role: memberships.role })
      .from(memberships)
      .where(and(eq(memberships.teamId, team), eq(memberships.userId, userId)));
    return m?.role === "leader";
  };
  // A purchase already recorded stays where it is: with its buyer, or on its team (moved only by one of the team's
  // leaders, to another team they lead). Anyone else holding a copy gets a 409.
  const had = await entitlementByExternalId(`apple:${t.originalTransactionId}`);
  let owner: { userId?: string; teamId?: string } = had?.teamId ? { teamId: had.teamId } : { userId: had?.userId ?? userId };
  if (had && !(had.teamId ? await leads(had.teamId) : had.userId === userId))
    throw new TeamError(409, "That purchase is already in use by another Cues account or team.");
  if (planOfProduct(t.productId) === "church" && teamId && teamId !== owner.teamId) {
    if (!(await leads(teamId))) throw new TeamError(403, "Only a leader of the team can put a Church team plan on it.");
    owner = { teamId };
  }
  return recordAppStoreTransaction(t, { ...owner, userId: owner.teamId ? userId : owner.userId });
}

/** The account an appAccountToken belongs to. */
export async function userOfAppAccountToken(token: string | undefined): Promise<string | null> {
  if (!token || !/^[0-9a-f-]{36}$/i.test(token)) return null;
  const [u] = await (await db()).select({ id: users.id }).from(users).where(eq(users.appAccountToken, token.toLowerCase()));
  return u?.id ?? null;
}

type Notification = {
  notificationType?: string;
  subtype?: string;
  data?: { bundleId?: string; environment?: string; signedTransactionInfo?: string; signedRenewalInfo?: string };
};

/**
 * An App Store Server Notification (v2): {"signedPayload": "<JWS>"}. Renewals, expiry, refunds and turning off
 * renewal update the plan the purchase gave; a purchase the app hasn't reported yet is filed under the account its
 * appAccountToken names. Returns what happened, for the log.
 */
export async function appStoreNotification(signedPayload: string): Promise<string> {
  const n = readAppStoreJWS<Notification>(signedPayload);
  const what = [n.notificationType, n.subtype].filter(Boolean).join("/");
  if (!n.data?.signedTransactionInfo) return `${what}: nothing to record`;
  if (n.data.bundleId && n.data.bundleId !== appleIDs().app) return `${what}: another app`;
  const t = readAppStoreJWS<AppStoreTransaction>(n.data.signedTransactionInfo);
  if (t.bundleId !== appleIDs().app || !planOfProduct(t.productId)) return `${what}: not a plan`;
  if (!(await countsAsPurchase(t))) return `${what}: test purchase, not counted`;
  const renewal = n.data.signedRenewalInfo ? readAppStoreJWS<{ autoRenewStatus?: number }>(n.data.signedRenewalInfo) : null;
  const renews = renewal ? renewal.autoRenewStatus === 1 : n.subtype !== "AUTO_RENEW_DISABLED";
  const had = await entitlementByExternalId(`apple:${t.originalTransactionId}`);
  if (had) {
    await recordAppStoreTransaction(t, { userId: had.userId ?? undefined, teamId: had.teamId ?? undefined }, renews);
    return `${what}: updated`;
  }
  const userId = await userOfAppAccountToken(t.appAccountToken);
  if (!userId) return `${what}: no account yet`;
  await recordAppStoreTransaction(t, { userId }, renews);
  return `${what}: recorded`;
}
