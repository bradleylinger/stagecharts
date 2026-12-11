import { body, fail, ok, tooMany } from "@/lib/api";
import { brand } from "@/lib/brand";
import { addToBetaList, resendConfigured, sendEmail } from "@/lib/resend";

const roles = ["lead", "band", "booth", "other"] as const;
type BetaRole = (typeof roles)[number];

const install: Record<BetaRole, string> = {
  lead: "Install it on the iPad you lead from, then set that device to Leading when it asks what it's for.",
  band: "Install it on your iPad or iPhone and choose Playing in the band. Your worship leader's device does the rest.",
  booth: "Install it on the iPad or Mac in the booth and choose Production. The mixer and mix assistant are under Production.",
  other: "Install it and it'll ask what the device is for, so you only see what you need.",
};

/**
 * The site's beta sign-up. Body: { email, role: "lead"|"band"|"booth"|"other", website? }
 * `website` is a field people never see; a bot that fills it in gets a quiet "ok".
 */
export async function POST(req: Request) {
  if (tooMany(req, 10, "beta")) return fail(429, "Too many sign-ups from this network. Try again in an hour.");
  const b = await body(req);
  if (!b) return fail(400, "That sign-up couldn't be read.");
  if (typeof b.website === "string" && b.website.trim()) return ok({ ok: true });

  const email = typeof b.email === "string" ? b.email.trim().toLowerCase() : "";
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return fail(400, "Check your email address.");
  const role: BetaRole = roles.find((r) => r === b.role) ?? "other";
  if (!resendConfigured()) return fail(503, "Sign-ups aren't open yet. Join the beta on TestFlight instead.");

  try {
    await addToBetaList(email, role);
  } catch (e) {
    console.error(e);
    return fail(502, "We couldn't add you just now. Try again in a minute.");
  }

  // The welcome email is a nice extra: if it fails, they're still on the list.
  const text = [
    `Thanks for joining the ${brand.name} beta list.`,
    "",
    `Get the beta on iPad or iPhone: ${brand.testFlightURL}`,
    `Get it for Mac: ${brand.macDownloadURL}`,
    "",
    install[role],
    "",
    `Questions or problems: reply to this email, or write to ${brand.supportEmail}.`,
    "",
    `You're getting this because this address was entered at ${brand.siteURL}. If that wasn't you, reply and we'll take it off the list.`,
  ].join("\n");
  const html = `<div style="font-family:system-ui,sans-serif;font-size:16px;line-height:1.5;color:#13203B;max-width:520px">
<p>Thanks for joining the ${brand.name} beta list.</p>
<p><a href="${brand.testFlightURL}" style="color:#D9480F;font-weight:bold">Get the beta on iPad or iPhone</a><br>
<a href="${brand.macDownloadURL}" style="color:#D9480F;font-weight:bold">Get it for Mac</a></p>
<p>${install[role]}</p>
<p>Questions or problems: reply to this email, or write to <a href="mailto:${brand.supportEmail}">${brand.supportEmail}</a>.</p>
<p style="color:#6B7896;font-size:13px">You're getting this because this address was entered at ${brand.siteURL}. If that wasn't you, reply and we'll take it off the list.</p>
</div>`;
  try {
    await sendEmail(email, `You're on the ${brand.name} beta list`, text, html);
  } catch (e) {
    console.error(e);
  }
  return ok({ ok: true }, 201);
}
