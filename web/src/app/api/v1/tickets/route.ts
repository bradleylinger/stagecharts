import { body, fail, failure, ok, tooMany } from "@/lib/api";
import { detailsMarker, receiptFor, reporterEmail, text, ubType, type TicketKind } from "@/lib/tickets";
import { createFeedback, projectId, userbackConfigured } from "@/lib/userback";

/** Whether reports can be sent (the app shows the form only when they can). */
export async function GET() {
  return ok({ tickets: userbackConfigured() && Boolean(process.env.TICKET_SECRET) });
}

/**
 * Sends a report from the app to Userback.
 * Body: { kind: "bug"|"feature"|"general", title, details, name?, email?, appDetails?: { [label]: string|number } }
 * Answers 201 { ticket: { receipt, id, key } }; the app keeps the receipt to see the ticket later.
 */
export async function POST(req: Request) {
  if (tooMany(req, 20)) return fail(429, "Too many reports from this network. Try again in an hour.");
  const b = await body(req);
  if (!b) return fail(400, "That report couldn't be read.");
  const kind = (["bug", "feature", "general"] as const).find((k) => k === b.kind) as TicketKind | undefined;
  const title = text(b.title, 200);
  const details = text(b.details, 20_000);
  if (!kind || !title || !details) return fail(400, "A report needs a type, a title and some details.");
  const name = text(b.name, 100);

  let description = details;
  const app = b.appDetails;
  if (app && typeof app === "object" && !Array.isArray(app)) {
    const lines = Object.entries(app as Record<string, unknown>)
      .slice(0, 30)
      .filter(([, v]) => typeof v === "string" || typeof v === "number")
      .map(([k, v]) => `${k.slice(0, 40)}: ${String(v).slice(0, 200)}`);
    if (lines.length) description += detailsMarker + lines.join("\n");
  }

  try {
    const f = await createFeedback({
      projectId: await projectId(),
      email: reporterEmail(b.email),
      ...(name ? { name } : {}),
      feedbackType: ubType[kind],
      title,
      description,
    });
    return ok({ ticket: { receipt: receiptFor(f.id), id: f.id, key: f.feedbackKey ?? null } }, 201);
  } catch (e) {
    return failure(e);
  }
}
