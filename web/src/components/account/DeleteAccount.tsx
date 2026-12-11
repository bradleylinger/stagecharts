"use client";

import { useClerk } from "@clerk/nextjs";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { focus } from "@/components/site/SiteChrome";

const button = `rounded-full px-5 py-2.5 text-[15px] font-bold ${focus}`;

export function DeleteAccount() {
  const { signOut } = useClerk();
  const router = useRouter();
  const [state, setState] = useState<"idle" | "asking" | "deleting" | "error">("idle");
  const [error, setError] = useState("");

  async function remove() {
    setState("deleting");
    try {
      const res = await fetch("/api/v1/me", { method: "DELETE" });
      if (!res.ok) {
        const body = await res.json().catch(() => ({}));
        throw new Error(body.error ?? "Couldn't delete your account.");
      }
      // The session ended with the account; signing out clears it from this browser.
      await signOut({ redirectUrl: "/" }).catch(() => router.replace("/"));
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't delete your account.");
      setState("error");
    }
  }

  if (state === "idle")
    return (
      <button type="button" onClick={() => setState("asking")} className={`${button} border-2 border-[#13203B]/20 text-[#13203B] hover:border-[#B42318] hover:text-[#B42318]`}>
        Delete account&hellip;
      </button>
    );

  return (
    <div role="group" aria-labelledby="delete-question" className="w-full max-w-xl rounded-2xl border-2 border-[#B42318]/30 bg-white p-5">
      <p id="delete-question" className="text-[17px] font-bold">
        Delete your account and every team you lead on your own? This can&rsquo;t be undone.
      </p>
      <p className="mt-2 text-[15px] text-[#4A5878]">Charts and sets on your devices aren&rsquo;t touched.</p>
      {state === "error" && (
        <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
      <div className="mt-4 flex flex-wrap gap-3">
        <button type="button" onClick={remove} disabled={state === "deleting"} className={`${button} bg-[#B42318] text-white hover:bg-[#8f1c13] disabled:opacity-60`}>
          {state === "deleting" ? "Deleting…" : "Delete my account"}
        </button>
        <button type="button" onClick={() => setState("idle")} disabled={state === "deleting"} className={`${button} text-[#13203B] hover:underline`}>
          Keep it
        </button>
      </div>
    </div>
  );
}
