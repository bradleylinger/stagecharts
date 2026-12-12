import { body, fail, ok } from "@/lib/api";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import { ownerSettings, setOwnerSetting } from "@/lib/settings";

// Owner settings, for /admin. GET: every setting's current value. PATCH {"key", "value"}: changes one.
// Anyone who isn't an owner gets a 404, as if this didn't exist.

async function owner(): Promise<string | Response> {
  const id = accountsConfigured() ? await signedInUserID() : null;
  return isOwner(id) ? id : fail(404, "Not found.");
}

export async function GET() {
  const id = await owner();
  if (id instanceof Response) return id;
  return ok(await ownerSettings());
}

export async function PATCH(req: Request) {
  const id = await owner();
  if (id instanceof Response) return id;
  const b = await body(req);
  if (!b || typeof b.key !== "string") return fail(400, "Send {\"key\", \"value\"}.");
  try {
    const now = await setOwnerSetting(b.key, b.value, id);
    console.info(`Owner setting ${b.key} = ${JSON.stringify(b.value)} by ${id}`);
    return ok(now);
  } catch (e) {
    return fail(400, (e as Error).message);
  }
}
