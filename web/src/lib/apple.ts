import "server-only";
import { createPrivateKey, createPublicKey, sign, verify, type JsonWebKey } from "node:crypto";

// Sign in with Apple, on our side of Clerk: revoking a person's Apple sign-in when they delete their account
// (Apple requires it for App Store apps) and reading Apple's server-to-server notifications.
//
// Set on Vercel by the owner (never in the repo):
//   APPLE_KEY_ID        the 10-character ID of the Sign in with Apple key
//   APPLE_PRIVATE_KEY   the key's .p8 text, BEGIN and END lines included
// The IDs below aren't secret; the env vars of the same names override them.

const appleHost = "https://appleid.apple.com";

export const appleIDs = () => ({
  team: process.env.APPLE_TEAM_ID ?? "7XA8LJU26H",
  /** The app's bundle ID: the client ID for sign-ins made in the app. */
  app: process.env.APPLE_BUNDLE_ID ?? "com.bradlinger.stagecharts",
  /** The Services ID: the client ID for sign-ins made on the website. */
  web: process.env.APPLE_SERVICES_ID ?? "com.bradlinger.stagecharts.web",
});

export const appleConfigured = () => Boolean(process.env.APPLE_KEY_ID && process.env.APPLE_PRIVATE_KEY);

const b64url = (b: Buffer | string) => Buffer.from(b).toString("base64url");

/** The short-lived signed "client secret" Apple wants with every token call, made from our key. */
export function clientSecret(clientID: string, now = Math.floor(Date.now() / 1000)): string {
  const keyID = process.env.APPLE_KEY_ID;
  const pem = process.env.APPLE_PRIVATE_KEY?.replace(/\\n/g, "\n");
  if (!keyID || !pem) throw new Error("APPLE_KEY_ID and APPLE_PRIVATE_KEY aren't set.");
  const header = b64url(JSON.stringify({ alg: "ES256", kid: keyID }));
  const claims = b64url(JSON.stringify({ iss: appleIDs().team, iat: now, exp: now + 300, aud: appleHost, sub: clientID }));
  const signature = sign("sha256", Buffer.from(`${header}.${claims}`), { key: createPrivateKey(pem), dsaEncoding: "ieee-p1363" });
  return `${header}.${claims}.${b64url(signature)}`;
}

async function post(path: string, form: Record<string, string>) {
  const res = await fetch(`${appleHost}${path}`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(form),
    signal: AbortSignal.timeout(8000),
  });
  const text = await res.text();
  return { ok: res.ok, status: res.status, json: (() => { try { return JSON.parse(text); } catch { return null; } })() };
}

async function revoke(clientID: string, token: string, hint: "refresh_token" | "access_token") {
  const r = await post("/auth/revoke", { client_id: clientID, client_secret: clientSecret(clientID), token, token_type_hint: hint });
  return r.ok;
}

/**
 * Revokes the person's Apple sign-in for Cues, so Cues leaves their Apple Account's list of apps. Two sources of
 * a token, best first: an authorization code the app got by asking the person to confirm with Apple just now
 * (traded for a refresh token), or the access token Clerk holds from their last Apple sign-in. Never throws:
 * deleting the account goes ahead whatever Apple says, and the outcome is logged.
 */
export async function revokeAppleSignIn(
  clerkUserID: string,
  opts: { authorizationCode?: string; clerkTokens: () => Promise<string[]> },
): Promise<"revoked" | "none" | "failed" | "not set up"> {
  if (!appleConfigured()) return "not set up";
  const { app, web } = appleIDs();
  try {
    if (opts.authorizationCode) {
      const t = await post("/auth/token", {
        client_id: app,
        client_secret: clientSecret(app),
        code: opts.authorizationCode,
        grant_type: "authorization_code",
      });
      const token = t.json?.refresh_token ?? t.json?.access_token;
      if (t.ok && typeof token === "string" && (await revoke(app, token, t.json?.refresh_token ? "refresh_token" : "access_token")))
        return "revoked";
      console.warn(`Apple: couldn't use the app's authorization code for ${clerkUserID} (${t.status} ${t.json?.error ?? ""})`);
    }
    const tokens = await opts.clerkTokens();
    if (!tokens.length) return opts.authorizationCode ? "failed" : "none";
    // A website sign-in's token belongs to the Services ID, an app sign-in's to the bundle ID; Apple refuses the
    // wrong one, so try both.
    for (const token of tokens) for (const client of [web, app]) if (await revoke(client, token, "access_token")) return "revoked";
    console.warn(`Apple: revoking ${clerkUserID}'s sign-in was refused`);
    return "failed";
  } catch (e) {
    console.warn(`Apple: revoking ${clerkUserID}'s sign-in failed`, e);
    return "failed";
  }
}

/** One of Apple's server-to-server notifications, once its signature has been checked. */
export type AppleEvent = {
  type: "email-disabled" | "email-enabled" | "consent-revoked" | "account-delete" | string;
  /** The person's Apple user ID, which Clerk keeps as the Apple connection's provider user ID. */
  sub: string;
  email?: string;
};

type Keys = { keys: (JsonWebKey & { kid: string })[] };
let keyCache: { at: number; keys: Keys } | null = null;

async function appleKeys(refresh = false): Promise<Keys> {
  if (!refresh && keyCache && Date.now() - keyCache.at < 3_600_000) return keyCache.keys;
  const res = await fetch(`${appleHost}/auth/keys`, { signal: AbortSignal.timeout(8000) });
  if (!res.ok) throw new Error(`Apple's keys: ${res.status}`);
  keyCache = { at: Date.now(), keys: (await res.json()) as Keys };
  return keyCache.keys;
}

/**
 * Checks a notification's signature against Apple's published keys and that it was meant for Cues, and returns
 * its event; null for anything that doesn't check out.
 */
export async function readAppleNotification(jws: unknown, now = Date.now()): Promise<AppleEvent | null> {
  if (typeof jws !== "string" || jws.length > 20_000) return null;
  const parts = jws.split(".");
  if (parts.length !== 3) return null;
  try {
    const header = JSON.parse(Buffer.from(parts[0], "base64url").toString());
    if (header.alg !== "RS256" || typeof header.kid !== "string") return null;
    let jwk = (await appleKeys()).keys.find((k) => k.kid === header.kid);
    if (!jwk) jwk = (await appleKeys(true)).keys.find((k) => k.kid === header.kid); // Apple rotated its keys
    if (!jwk) return null;
    const good = verify(
      "sha256",
      Buffer.from(`${parts[0]}.${parts[1]}`),
      createPublicKey({ key: jwk, format: "jwk" }),
      Buffer.from(parts[2], "base64url"),
    );
    if (!good) return null;
    const claims = JSON.parse(Buffer.from(parts[1], "base64url").toString());
    const { app, web } = appleIDs();
    const aud = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (claims.iss !== appleHost || !aud.some((a: unknown) => a === app || a === web)) return null;
    if (typeof claims.exp === "number" && claims.exp * 1000 < now - 300_000) return null;
    const events = typeof claims.events === "string" ? JSON.parse(claims.events) : claims.events;
    if (!events || typeof events.type !== "string" || typeof events.sub !== "string") return null;
    return { type: events.type, sub: events.sub, email: typeof events.email === "string" ? events.email : undefined };
  } catch {
    return null;
  }
}

/**
 * For the owners' page: whether Apple accepts our key, by asking it to revoke a token that doesn't exist. Apple
 * answers "invalid_client" only when the key, key ID or team ID is wrong; anything else means the key works.
 * Touches no one's account.
 */
export async function checkAppleKey(): Promise<{ ok: boolean; message: string }> {
  if (!appleConfigured()) return { ok: false, message: "Not set up: APPLE_KEY_ID and APPLE_PRIVATE_KEY aren't set." };
  let secret: string;
  try {
    secret = clientSecret(appleIDs().web);
  } catch {
    return { ok: false, message: "APPLE_PRIVATE_KEY couldn't be read. Paste the whole .p8 file, BEGIN and END lines included." };
  }
  try {
    const r = await post("/auth/revoke", { client_id: appleIDs().web, client_secret: secret, token: "cues-key-check", token_type_hint: "access_token" });
    if (r.json?.error === "invalid_client")
      return { ok: false, message: "Apple refused the key. Check that APPLE_KEY_ID matches the key in APPLE_PRIVATE_KEY." };
    return { ok: true, message: "Working: Apple accepts the key." };
  } catch {
    return { ok: false, message: "Couldn't reach Apple just now. Reload to check again." };
  }
}
