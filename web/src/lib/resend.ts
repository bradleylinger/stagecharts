import "server-only";

// Resend, for the beta list. Set on Vercel:
//   RESEND_API_KEY     a Resend API key (needed)
//   RESEND_SEGMENT_ID  the segment that holds the beta list (optional; without it contacts are added unsegmented)
//   RESEND_FROM        e.g. "Cues <hello@usecues.app>", on a domain verified in Resend (optional; without it no welcome email)
const api = "https://api.resend.com";

export const resendConfigured = () => Boolean(process.env.RESEND_API_KEY);

async function call(method: string, path: string, body?: unknown) {
  const res = await fetch(api + path, {
    method,
    headers: { authorization: `Bearer ${process.env.RESEND_API_KEY}`, "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
    cache: "no-store",
  });
  if (!res.ok) {
    const detail = await res.text().catch(() => "");
    throw new Error(`Resend ${method} ${path} answered ${res.status}: ${detail.slice(0, 300)}`);
  }
  return res.json().catch(() => ({}));
}

/**
 * Adds someone to the beta list, or updates them if they're already on it.
 * `role` is kept as a contact property; define a text property named "role" in Resend first,
 * or it's left off (Resend refuses properties it doesn't know).
 */
export async function addToBetaList(email: string, role: string) {
  const segment = process.env.RESEND_SEGMENT_ID;
  const base = { email, unsubscribed: false, ...(segment ? { segments: [{ id: segment }] } : {}) };
  try {
    await call("POST", "/contacts", { ...base, properties: { role } });
    return;
  } catch (e) {
    console.warn(String(e));
  }
  // Already on the list, or no "role" property yet: update them, then try again without the role.
  try {
    await call("PATCH", `/contacts/${encodeURIComponent(email)}`, { unsubscribed: false, properties: { role } });
    if (segment) await call("POST", `/contacts/${encodeURIComponent(email)}/segments/${segment}`).catch(() => {});
    return;
  } catch (e) {
    console.warn(String(e));
  }
  await call("POST", "/contacts", base);
}

export async function sendEmail(to: string, subject: string, text: string, html: string) {
  const from = process.env.RESEND_FROM;
  if (!from) return false;
  await call("POST", "/emails", { from, to, subject, text, html });
  return true;
}
