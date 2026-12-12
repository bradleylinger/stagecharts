"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { call } from "@/components/account/call";
import { focus } from "@/components/site/SiteChrome";

const button = `rounded-full px-5 py-2.5 text-[15px] font-bold disabled:opacity-60 ${focus}`;

/** For leaders: takes the set off the band pages. The set stays in the app. */
export function DeleteSet({ teamId, setId, name }: { teamId: string; setId: string; name: string }) {
  const router = useRouter();
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function remove() {
    setBusy(true);
    try {
      await call(`/api/v1/teams/${teamId}/sets/${setId}`, "DELETE");
      router.push("/band");
      router.refresh();
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't remove the set.");
      setBusy(false);
    }
  }

  return (
    <div className="mt-12">
      {asking ? (
        <div role="group" aria-label="Remove the set" className="max-w-xl rounded-2xl border-2 border-[#B42318]/30 bg-white p-5">
          <p className="text-[17px] font-bold">Take &ldquo;{name}&rdquo; off the band pages? It stays in your app, and you can send it again.</p>
          {error && (
            <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
              {error}
            </p>
          )}
          <div className="mt-4 flex flex-wrap gap-3">
            <button type="button" onClick={remove} disabled={busy} className={`${button} bg-[#B42318] text-white hover:bg-[#8f1c13]`}>
              {busy ? "Removing…" : "Remove the set"}
            </button>
            <button type="button" onClick={() => setAsking(false)} disabled={busy} className={`${button} text-[#13203B] hover:underline`}>
              Cancel
            </button>
          </div>
        </div>
      ) : (
        <button type="button" onClick={() => setAsking(true)} className={`${button} border-2 border-[#13203B]/20 text-[#13203B] hover:border-[#B42318] hover:text-[#B42318]`}>
          Remove from the band pages&hellip;
        </button>
      )}
    </div>
  );
}
