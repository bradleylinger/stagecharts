import { fail, ok } from "@/lib/api";
import { accountsConfigured, appleEvent } from "@/lib/account";
import { readAppleNotification } from "@/lib/apple";
import { databaseConfigured } from "@/db";

// Apple's server-to-server notifications for Sign in with Apple: someone stopped using Apple with Cues, deleted
// their Apple Account, or turned their Hide My Email forwarding off or on. Set as the App ID's notification
// endpoint: https://www.usecues.app/api/apple/notifications

export async function POST(req: Request) {
  if (!accountsConfigured() || !databaseConfigured()) return fail(503, "Accounts aren't open yet.");
  let payload: unknown;
  try {
    payload = (JSON.parse((await req.text()).slice(0, 50_000)) as { payload?: unknown }).payload;
  } catch {
    return fail(400, "Not a notification.");
  }
  const event = await readAppleNotification(payload);
  if (!event) return fail(400, "Not a notification from Apple.");
  try {
    const result = await appleEvent(event);
    console.info(`Apple ${event.type}: ${result}`);
    return ok({ received: true });
  } catch (e) {
    console.error(`Apple ${event.type} failed`, e);
    return fail(500, "Couldn't act on that notification.");
  }
}
