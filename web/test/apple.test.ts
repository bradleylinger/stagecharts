import assert from "node:assert/strict";
import { createPublicKey, generateKeyPairSync, sign, verify } from "node:crypto";
import { afterEach, test } from "node:test";
import { fake } from "./stubs/clerk";
import { appleEvent } from "@/lib/account";
import { clientSecret, readAppleNotification, revokeAppleSignIn } from "@/lib/apple";
import * as T from "@/lib/teams";
import { people } from "./helpers";

const ours = generateKeyPairSync("ec", { namedCurve: "P-256" });
process.env.APPLE_KEY_ID = "KEY1234567";
process.env.APPLE_PRIVATE_KEY = ours.privateKey.export({ type: "pkcs8", format: "pem" }).toString().replace(/\n/g, "\\n");

const apples = generateKeyPairSync("rsa", { modulusLength: 2048 });
const appleJWK = { ...apples.publicKey.export({ format: "jwk" }), kid: "apple1", alg: "RS256", use: "sig" };

type Call = { url: string; form: Record<string, string> };
let calls: Call[] = [];
const realFetch = globalThis.fetch;
function appleServer(answer: (c: Call) => { status?: number; body: unknown }) {
  calls = [];
  globalThis.fetch = (async (input: string | URL, init?: RequestInit) => {
    const url = String(input);
    if (url.endsWith("/auth/keys")) return Response.json({ keys: [appleJWK] });
    const form = Object.fromEntries(new URLSearchParams(String(init?.body ?? "")));
    const c = { url, form };
    calls.push(c);
    const a = answer(c);
    return Response.json(a.body, { status: a.status ?? 200 });
  }) as typeof fetch;
}
afterEach(() => {
  globalThis.fetch = realFetch;
});

const part = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64url");
function appleJWS(claims: Record<string, unknown>, key = apples.privateKey, kid = "apple1") {
  const head = `${part({ alg: "RS256", kid })}.${part(claims)}`;
  return `${head}.${sign("sha256", Buffer.from(head), key).toString("base64url")}`;
}
const now = Math.floor(Date.now() / 1000);
const event = (type: string, sub = "001234.apple") => ({
  iss: "https://appleid.apple.com",
  aud: "com.bradlinger.stagecharts",
  iat: now,
  exp: now + 600,
  events: JSON.stringify({ type, sub, event_time: Date.now() }),
});

test("the client secret is signed with our key and names the right client", () => {
  const [h, c, s] = clientSecret("com.bradlinger.stagecharts.web").split(".");
  assert.deepEqual(JSON.parse(Buffer.from(h, "base64url").toString()), { alg: "ES256", kid: "KEY1234567" });
  const claims = JSON.parse(Buffer.from(c, "base64url").toString());
  assert.equal(claims.iss, "7XA8LJU26H");
  assert.equal(claims.sub, "com.bradlinger.stagecharts.web");
  assert.equal(claims.aud, "https://appleid.apple.com");
  assert.ok(claims.exp > claims.iat);
  assert.ok(verify("sha256", Buffer.from(`${h}.${c}`), { key: createPublicKey(ours.privateKey), dsaEncoding: "ieee-p1363" }, Buffer.from(s, "base64url")));
});

test("only Apple's own notifications for Cues are believed", async () => {
  appleServer(() => ({ body: {} }));
  assert.deepEqual(await readAppleNotification(appleJWS(event("consent-revoked"))), { type: "consent-revoked", sub: "001234.apple", email: undefined });
  const web = { ...event("account-delete"), aud: "com.bradlinger.stagecharts.web" };
  assert.equal((await readAppleNotification(appleJWS(web)))?.type, "account-delete");
  const forger = generateKeyPairSync("rsa", { modulusLength: 2048 });
  assert.equal(await readAppleNotification(appleJWS(event("account-delete"), forger.privateKey)), null, "wrong key");
  assert.equal(await readAppleNotification(appleJWS(event("account-delete"), apples.privateKey, "other")), null, "unknown key");
  assert.equal(await readAppleNotification(appleJWS({ ...event("account-delete"), aud: "com.someone.else" })), null, "another app");
  assert.equal(await readAppleNotification(appleJWS({ ...event("account-delete"), iss: "https://evil.example" })), null, "issuer");
  assert.equal(await readAppleNotification(appleJWS({ ...event("account-delete"), exp: now - 3600 })), null, "expired");
  assert.equal(await readAppleNotification("not.a.jws"), null);
  assert.equal(await readAppleNotification(42), null);
});

test("revoking: the app's code first, then Clerk's token, and never an error", async () => {
  appleServer((c) => (c.url.endsWith("/auth/token") ? { body: { refresh_token: "r1", access_token: "a1" } } : { body: {} }));
  assert.equal(await revokeAppleSignIn("u", { authorizationCode: "code1", clerkTokens: async () => ["never"] }), "revoked");
  assert.equal(calls[0].form.grant_type, "authorization_code");
  assert.equal(calls[0].form.client_id, "com.bradlinger.stagecharts");
  assert.deepEqual([calls[1].form.token, calls[1].form.token_type_hint], ["r1", "refresh_token"]);
  assert.equal(calls.length, 2);

  // A website sign-in's token: the Services ID is refused here, so the bundle ID is tried next.
  appleServer((c) => (c.form.client_id === "com.bradlinger.stagecharts" ? { body: {} } : { status: 400, body: { error: "invalid_client" } }));
  assert.equal(await revokeAppleSignIn("u", { clerkTokens: async () => ["t1"] }), "revoked");
  assert.deepEqual(calls.map((c) => c.form.client_id), ["com.bradlinger.stagecharts.web", "com.bradlinger.stagecharts"]);
  assert.equal(calls[1].form.token_type_hint, "access_token");

  appleServer(() => ({ body: {} }));
  assert.equal(await revokeAppleSignIn("u", { clerkTokens: async () => [] }), "none");
  assert.equal(calls.length, 0);

  globalThis.fetch = (async () => {
    throw new Error("offline");
  }) as typeof fetch;
  assert.equal(await revokeAppleSignIn("u", { clerkTokens: async () => ["t1"] }), "failed");

  const key = process.env.APPLE_PRIVATE_KEY;
  delete process.env.APPLE_PRIVATE_KEY;
  assert.equal(await revokeAppleSignIn("u", { clerkTokens: async () => ["t1"] }), "not set up");
  process.env.APPLE_PRIVATE_KEY = key;
});

test("acting on Apple's notifications", async () => {
  await people("apple-only", "apple-and-email", "bandmate");
  const team = (await T.createTeam("apple-only", "Apple band")).team.id;
  await T.joinTeam((await T.teamDetail(team, "apple-only")).invite!.code, "bandmate");

  const relay = { emailAddress: "x@privaterelay.appleid.com", verification: { status: "verified" } };
  const appleAccount = { id: "ea1", provider: "oauth_apple", providerUserId: "S" };
  const clerkUsers: Record<string, object> = {
    "apple-only": { id: "apple-only", emailAddresses: [relay], externalAccounts: [appleAccount], passwordEnabled: false },
    "apple-and-email": { id: "apple-and-email", emailAddresses: [relay, { emailAddress: "me@example.com", verification: { status: "verified" } }], externalAccounts: [appleAccount], passwordEnabled: false },
  };
  const log: string[] = [];
  let who = "apple-only";
  fake.users.searchUsers = (async (p: { provider: string; providerUserId: string[] }) => {
    assert.equal(p.provider, "oauth_apple");
    return { data: p.providerUserId[0] === "nobody" ? [] : [clerkUsers[who]] };
  }) as never;
  fake.users.deleteUserExternalAccount = (async (p: { userId: string }) => log.push(`unlink ${p.userId}`)) as never;
  fake.users.deleteUser = (async (id: string) => log.push(`delete ${id}`)) as never;
  fake.sessions.getSessionList = (async () => ({ data: [{ id: "sess1" }] })) as never;
  fake.sessions.revokeSession = (async (id: string) => log.push(`revoke ${id}`)) as never;

  assert.equal(await appleEvent({ type: "email-disabled", sub: "S" }), "nothing to do");
  assert.equal(await appleEvent({ type: "consent-revoked", sub: "nobody" }), "no such person");
  await appleEvent({ type: "consent-revoked", sub: "S" });
  assert.deepEqual(log, ["revoke sess1"]);

  log.length = 0;
  who = "apple-and-email";
  await appleEvent({ type: "account-delete", sub: "S" });
  assert.deepEqual(log, ["unlink apple-and-email", "revoke sess1"], "kept, with Apple taken off");

  log.length = 0;
  who = "apple-only";
  await appleEvent({ type: "account-delete", sub: "S" });
  assert.deepEqual(log, ["delete apple-only"], "Apple was the only way in");
  await assert.rejects(T.teamDetail(team, "bandmate"), "a team they led alone goes with their account, as for any deletion");
});

test("the owners' key check tells a refused key from a working one", async () => {
  const { checkAppleKey } = await import("@/lib/apple");
  appleServer(() => ({ body: {} }));
  assert.equal((await checkAppleKey()).ok, true);
  assert.equal(calls[0].form.token, "cues-key-check");
  appleServer(() => ({ status: 400, body: { error: "invalid_client" } }));
  assert.match((await checkAppleKey()).message, /refused/);
  appleServer(() => ({ status: 400, body: { error: "invalid_grant" } }));
  assert.equal((await checkAppleKey()).ok, true, "only invalid_client means the key is wrong");
});
