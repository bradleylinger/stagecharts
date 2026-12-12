"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { focus } from "@/components/site/SiteChrome";
import { call } from "./call";

export function JoinTeam({ code }: { code: string }) {
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function join() {
    setBusy(true);
    setError("");
    try {
      const t = await call<{ team: { id: string } }>(`/api/v1/join/${encodeURIComponent(code)}`, "POST");
      router.push(`/account/teams/${t.team.id}`);
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't join the team.");
      setBusy(false);
    }
  }

  return (
    <div className="mt-6">
      <button
        type="button"
        onClick={join}
        disabled={busy}
        className={`rounded-full bg-[#D9480F] px-6 py-3 text-[17px] font-bold text-white hover:bg-[#b93c0b] disabled:opacity-60 ${focus}`}
      >
        {busy ? "Joining…" : "Join the team"}
      </button>
      {error && (
        <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
    </div>
  );
}
