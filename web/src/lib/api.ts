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

/**
 * A larger JSON body (Send to band), up to `max` bytes as sent. The app may gzip it (Content-Encoding: gzip), which
 * makes a set about a tenth of the size. Raw or zlib deflate (Content-Encoding: deflate) works too. Returns the object, or a Response to send instead.
 */
export async function largeBody(req: Request, max = 4_400_000): Promise<Record<string, unknown> | Response> {
  const declared = Number(req.headers.get("content-length") ?? 0);
  if (declared > max) return fail(413, "That set is too big to send in one go. Try fewer songs, or send PDFs separately.");
  const raw = new Uint8Array(await req.arrayBuffer());
  if (raw.length > max) return fail(413, "That set is too big to send in one go. Try fewer songs, or send PDFs separately.");
  let bytes: Uint8Array<ArrayBuffer> = raw;
  const encoding = (req.headers.get("content-encoding") ?? "").toLowerCase().trim();
  if (encoding === "gzip" || encoding === "deflate") {
    // "deflate" is meant to be zlib-wrapped, but Foundation's .zlib gives raw deflate, so both are tried.
    const formats: CompressionFormat[] = encoding === "gzip" ? ["gzip"] : ["deflate", "deflate-raw"];
    let out: Uint8Array<ArrayBuffer> | null = null;
    for (const f of formats) {
      try {
        out = new Uint8Array(await new Response(new Blob([raw]).stream().pipeThrough(new DecompressionStream(f))).arrayBuffer());
        break;
      } catch {}
    }
    if (!out) return fail(400, "The set didn't arrive whole. Send it again.");
    if (out.length > 40_000_000) return fail(413, "That set is too big to send.");
    bytes = out;
  }
  try {
    const v = JSON.parse(new TextDecoder().decode(bytes));
    if (v && typeof v === "object" && !Array.isArray(v)) return v;
  } catch {}
  return fail(400, "What was sent isn't a set the website can read.");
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
