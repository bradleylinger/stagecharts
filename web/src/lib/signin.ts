import "server-only";
import { redirect } from "next/navigation";

/** Sends a signed-out reader to sign in, then back to `path`. */
export function signInFirst(path: string): never {
  redirect(`/sign-in?redirect_url=${encodeURIComponent(path)}`);
}
