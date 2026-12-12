import { NotFromApple, appStoreNotification } from "@/lib/appstore";

// App Store Server Notifications, version 2. Set this address for both Production and Sandbox in App Store
// Connect → the app → App Information. Apple retries anything but a 200: a notification that isn't Apple's gets
// 400, and one we couldn't record (the database was down) 500, so Apple sends it again later.

export async function POST(req: Request) {
  let signed: unknown;
  try {
    signed = ((await req.json()) as { signedPayload?: unknown }).signedPayload;
  } catch {
    return new Response("Expected JSON.", { status: 400 });
  }
  if (typeof signed !== "string") return new Response("Expected signedPayload.", { status: 400 });
  try {
    console.log(`App Store notification: ${await appStoreNotification(signed)}`);
    return new Response(null, { status: 200 });
  } catch (e) {
    if (e instanceof NotFromApple) {
      console.warn(`App Store notification refused: ${e.message}`);
      return new Response("Not a valid App Store notification.", { status: 400 });
    }
    console.error("App Store notification not recorded", e);
    return new Response("Try again later.", { status: 500 });
  }
}
