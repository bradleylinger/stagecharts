"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { call } from "@/components/account/call";
import { focus } from "@/components/site/SiteChrome";

export type PlanRow = {
  externalId: string | null;
  plan: "leader" | "church";
  source: string;
  status: string;
  endsAt: string | null;
  renews: number;
  createdAt: string;
  who: string;
};

const planName = { leader: "Leader", church: "Church team" } as const;
const sourceName: Record<string, string> = { stripe: "Stripe", apple: "App Store", grant: "Given by an owner" };
const day = (iso: string) => new Date(iso).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
const field = `rounded-xl border-2 border-[#13203B]/20 bg-white px-4 py-2 text-[17px] ${focus}`;

/** Who has a plan, and owners' grants: give a plan to a person or team, or end a grant. */
export function OwnerPlans({ rows }: { rows: PlanRow[] }) {
  const router = useRouter();
  const [who, setWho] = useState("");
  const [plan, setPlan] = useState<"leader" | "church">("leader");
  const [months, setMonths] = useState("12");
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [done, setDone] = useState("");

  async function give(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    setDone("");
    try {
      await call("/api/admin/plans", "POST", { who, plan, months: months === "none" ? null : Number(months), note: note || undefined });
      setDone(`Gave ${planName[plan]} to ${who}.`);
      setWho("");
      setNote("");
      router.refresh();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't give the plan. Try again.");
    } finally {
      setBusy(false);
    }
  }

  async function end(id: string, label: string) {
    setBusy(true);
    setError("");
    setDone("");
    try {
      await call("/api/admin/plans", "DELETE", { id });
      setDone(`Ended the plan given to ${label}.`);
      router.refresh();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't end it. Try again.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div>
      <form onSubmit={give} className="mt-4 grid max-w-2xl gap-3 sm:grid-cols-2">
        <label className="flex flex-col gap-1 text-[15px] font-bold sm:col-span-2">
          Email, user ID, or team ID
          <input required value={who} onChange={(e) => setWho(e.target.value)} className={field} placeholder="pat@example.com" />
        </label>
        <label className="flex flex-col gap-1 text-[15px] font-bold">
          Plan
          <select value={plan} onChange={(e) => setPlan(e.target.value as "leader" | "church")} className={field}>
            <option value="leader">Leader</option>
            <option value="church">Church team</option>
          </select>
        </label>
        <label className="flex flex-col gap-1 text-[15px] font-bold">
          For
          <select value={months} onChange={(e) => setMonths(e.target.value)} className={field}>
            <option value="1">1 month</option>
            <option value="3">3 months</option>
            <option value="6">6 months</option>
            <option value="12">1 year</option>
            <option value="none">No end</option>
          </select>
        </label>
        <label className="flex flex-col gap-1 text-[15px] font-bold sm:col-span-2">
          Note for owners (optional)
          <input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} className={field} placeholder="Beta tester, founding church…" />
        </label>
        <div className="sm:col-span-2">
          <button disabled={busy} className={`rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] disabled:opacity-60 ${focus}`}>
            Give plan
          </button>
          <p className="mt-2 text-[14px] text-[#4A5878]">A team can get the Church team plan; its first leaders and production members have it, as many as the settings above say.</p>
        </div>
      </form>
      <p role="status" className="mt-3 min-h-6 text-[15px] font-bold text-[#2F6B3A]">
        {done}
      </p>
      {error && (
        <p role="alert" className="rounded-2xl border-2 border-[#B42318]/30 bg-white p-4 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}

      {rows.length ? (
        <ul className="mt-4 divide-y divide-[#13203B]/10">
          {rows.map((r) => {
            const live = ["active", "trialing", "past_due"].includes(r.status) && (!r.endsAt || new Date(r.endsAt) > new Date());
            return (
              <li key={r.externalId ?? r.createdAt} className="flex flex-wrap items-baseline justify-between gap-3 py-3">
                <span>
                  <span className="block text-lg font-bold">
                    {r.who}: {planName[r.plan]}
                  </span>
                  <span className="block text-[15px] text-[#4A5878]">
                    {[
                      sourceName[r.source] ?? r.source,
                      live ? (r.endsAt ? `${r.renews ? "renews" : "ends"} ${day(r.endsAt)}` : "no end") : `ended (${r.status.replace("_", " ")})`,
                      `since ${day(r.createdAt)}`,
                    ].join(", ")}
                  </span>
                </span>
                {r.source === "grant" && live && r.externalId && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => end(r.externalId!, r.who)}
                    className={`rounded-full border-2 border-[#13203B]/20 px-4 py-1.5 text-[15px] font-bold disabled:opacity-60 ${focus}`}
                  >
                    End now<span className="sr-only"> for {r.who}</span>
                  </button>
                )}
              </li>
            );
          })}
        </ul>
      ) : (
        <p className="mt-4 text-[17px] text-[#33415F]">No plans yet. During the beta everyone has Leader without one.</p>
      )}
    </div>
  );
}
