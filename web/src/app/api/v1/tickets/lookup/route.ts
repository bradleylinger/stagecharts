import { body, fail, failure, ok } from "@/lib/api";
import { idFromReceipt, loadTicket, type Ticket } from "@/lib/tickets";
import { UserbackError } from "@/lib/userback";

/**
 * The tickets for the receipts the app holds (POST, so receipts stay out of URLs and logs).
 * Body: { receipts: string[] } (up to 50). Answers { tickets: Ticket[], gone: string[] } — `gone` lists receipts
 * whose report was deleted in Userback, so the app can drop them. Receipts this server didn't make are ignored.
 */
export async function POST(req: Request) {
  const b = await body(req);
  const receipts = Array.isArray(b?.receipts) ? (b.receipts as unknown[]).slice(0, 50) : null;
  if (!receipts) return fail(400, "No receipts.");
  const ids = receipts.map((r) => [r as string, idFromReceipt(r)] as const).filter(([, id]) => id !== null);

  try {
    const tickets: Ticket[] = [];
    const gone: string[] = [];
    // A few at a time, to go easy on Userback's rate limit.
    for (let i = 0; i < ids.length; i += 5) {
      const batch = await Promise.all(
        ids.slice(i, i + 5).map(async ([receipt, id]) => {
          try {
            return await loadTicket(id!);
          } catch (e) {
            if (e instanceof UserbackError && e.status === 404) gone.push(receipt);
            else throw e;
            return null;
          }
        }),
      );
      tickets.push(...batch.filter((t): t is Ticket => t !== null));
    }
    return ok({ tickets, gone });
  } catch (e) {
    return failure(e);
  }
}
