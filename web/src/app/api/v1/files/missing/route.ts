import { body, fail } from "@/lib/api";
import { missingFiles } from "@/lib/sets";
import { signedIn } from "@/lib/v1";

// POST {"sha256": ["…", …]}: which of these PDFs and practice tracks the website doesn't have yet, so Send to band
// uploads only those.
// Answers {"missing": […]}.

export async function POST(req: Request) {
  const b = await body(req);
  if (!b || !Array.isArray(b.sha256)) return fail(400, "Send the PDFs' SHA-256 fingerprints as {\"sha256\": [...]}.");
  const hashes = b.sha256.filter((h): h is string => typeof h === "string").map((h) => h.toLowerCase());
  return signedIn(async () => ({ missing: await missingFiles(hashes) }));
}
