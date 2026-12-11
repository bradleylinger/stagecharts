import { body, fail, failure, ok } from "@/lib/api";
import { idFromReceipt, loadTicket, reporterEmail, text } from "@/lib/tickets";
import { closedWorkflow, createComment, setWorkflow } from "@/lib/userback";

/**
 * The reporter closes their ticket (they're satisfied it's been dealt with). Body: { receipt, note?, name?, email? }.
 * Moves it to the closed status (USERBACK_CLOSED_STATUS, or the project's "Closed"/"Resolved"…) and notes in
 * Userback that the reporter closed it. Answers { ticket }.
 */
export async function POST(req: Request) {
  const b = await body(req);
  const id = idFromReceipt(b?.receipt);
  if (id === null) return fail(403, "That isn't one of your reports.");

  try {
    const now = await loadTicket(id);
    if (now.closed) return ok({ ticket: now });
    const note = text(b!.note, 10_000);
    await setWorkflow(id, (await closedWorkflow()).id);
    await createComment({
      feedbackId: id,
      comment: note ? `Closed by the reporter: ${note}` : "Closed by the reporter.",
      isPublic: true,
      guestName: text(b!.name, 100) || "StageCharts user",
      guestEmail: reporterEmail(b!.email),
    });
    return ok({ ticket: await loadTicket(id) });
  } catch (e) {
    return failure(e);
  }
}
