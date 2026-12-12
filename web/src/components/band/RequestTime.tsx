import { Suspense } from "react";
import { connection } from "next/server";

async function Connection() {
  await connection();
  return null;
}

/**
 * Renders nothing; tells Next.js the page is meant to be rendered per request, so its title (which needs the
 * signed-in reader) can stream in even where the rest of the page could be prerendered.
 */
export function RequestTime() {
  return (
    <Suspense fallback={null}>
      <Connection />
    </Suspense>
  );
}
