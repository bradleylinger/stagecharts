import "server-only";
import { UserbackError } from "./userback";

export function fail(status: number, error: string): Response {
  return Response.json({ error }, { status, headers: { "cache-control": "no-store" } });
}

export function ok(body: unknown, status = 200): Response {
  return Response.json(body, { status, headers: { "cache-control": "no-store" } });
}

/** The JSON body (up to 64 KB), or null. */
export async function body(req: Request): Promise<Record<string, unknown> | null> {
  const raw = await req.text();
  if (raw.length > 64_000) return null;
  try {
    const v = JSON.parse(raw);
    return v && typeof v === "object" && !Array.isArray(v) ? v : null;
  } catch {
    return null;
  }
}

/** Turns a thrown error into a reply the app can show. */
export function failure(e: unknown): Response {
  if (e instanceof UserbackError) {
    if (e.status === 404) return fail(404, "That report no longer exists.");
    if (e.status === 503) return fail(503, "Reports aren't set up on the server yet.");
    return fail(502, "The feedback service didn't answer. Try again later.");
  }
  console.error(e);
  return fail(500, "Something went wrong on the server.");
}

// A light brake on one address sending lots of reports (per server instance; a Vercel Firewall rate-limit rule on
// /api/v1/tickets is the real limit).
const recent = new Map<string, number[]>();

export function tooMany(req: Request, perHour: number, bucket = "tickets"): boolean {
  const ip = `${bucket}:${req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "unknown"}`;
  const now = Date.now();
  const times = (recent.get(ip) ?? []).filter((t) => now - t < 3_600_000);
  if (times.length >= perHour) return true;
  times.push(now);
  recent.set(ip, times);
  if (recent.size > 5000) recent.clear();
  return false;
}
