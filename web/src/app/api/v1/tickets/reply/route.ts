import { body, fail, failure, ok, tooMany } from "@/lib/api";
import { idFromReceipt, loadTicket, reporterEmail, text } from "@/lib/tickets";
import { createComment } from "@/lib/userback";

/**
 * Adds the reporter's reply to their ticket. Body: { receipt, text, name?, email? }.
 * Answers { ticket } (the ticket as it is now). Closed tickets don't take replies.
 */
export async function POST(req: Request) {
  if (tooMany(req, 60)) return fail(429, "Too many replies from this network. Try again in an hour.");
  const b = await body(req);
  const id = idFromReceipt(b?.receipt);
  if (id === null) return fail(403, "That isn't one of your reports.");
  const reply = text(b!.text, 10_000);
  if (!reply) return fail(400, "Write a reply first.");

  try {
    const now = await loadTicket(id);
    if (now.closed) return fail(409, "This report is closed.");
    await createComment({
      feedbackId: id,
      comment: reply,
      isPublic: true,
      guestName: text(b!.name, 100) || "StageCharts user",
      guestEmail: reporterEmail(b!.email),
    });
    return ok({ ticket: await loadTicket(id) });
  } catch (e) {
    return failure(e);
  }
}
