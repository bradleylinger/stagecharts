// The web pages use the same /api/v1 routes as the app, so the two can't drift apart.

/** Sends a request to the site's API and returns the JSON, or throws an Error with the server's message. */
export async function call<T = unknown>(path: string, method: string, json?: unknown): Promise<T> {
  const res = await fetch(path, {
    method,
    headers: json === undefined ? undefined : { "content-type": "application/json" },
    body: json === undefined ? undefined : JSON.stringify(json),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body.error ?? "Something went wrong. Try again.");
  return body as T;
}
