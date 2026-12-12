"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { focus } from "@/components/site/SiteChrome";
import { call } from "./call";

/** Makes the person's own team (or finds it) and opens it, where the invite link is. */
export function StartTeam() {
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function start() {
    setBusy(true);
    setError("");
    try {
      const t = await call<{ team: { id: string } }>("/api/v1/teams/mine", "POST");
      router.push(`/account/teams/${t.team.id}`);
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't start your team.");
      setBusy(false);
    }
  }

  return (
    <div className="mt-5">
      <button
        type="button"
        onClick={start}
        disabled={busy}
        className={`rounded-full bg-[#D9480F] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#b93c0b] disabled:opacity-60 ${focus}`}
      >
        {busy ? "Starting your team…" : "Invite your band"}
      </button>
      {error && (
        <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
    </div>
  );
}
