"use client";

import { useState } from "react";
import { focus } from "@/components/site/SiteChrome";
import { call } from "./call";

type Plan = "leader" | "church";
type Period = "yearly" | "monthly";

const prices: Record<Plan, Record<Period, string>> = {
  leader: { yearly: "$39 a year", monthly: "$4.99 a month" },
  church: { yearly: "$149 a year", monthly: "$14.99 a month" },
};
const about: Record<Plan, { name: string; who: string }> = {
  leader: { name: "Leader", who: "For you: lead teams and send sets, on all your devices." },
  church: { name: "Church team", who: "For one team: its leaders and its production desk." },
};

/** Choosing a plan, then off to Stripe's checkout page. */
export function BuyPlan({ led, start }: { led: { id: string; name: string }[]; start?: Plan }) {
  const [plan, setPlan] = useState<Plan>(start ?? "leader");
  const [period, setPeriod] = useState<Period>("yearly");
  const [team, setTeam] = useState(led[0]?.id ?? "new");
  const [teamName, setTeamName] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function go(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const body =
        plan === "church" ? { plan, period, ...(team === "new" ? { teamName } : { teamId: team }) } : { plan, period };
      const { url } = await call<{ url: string }>("/api/v1/purchases/stripe/checkout", "POST", body);
      window.location.assign(url);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't start checkout. Try again.");
      setBusy(false);
    }
  }

  const radio = "size-5 accent-[#13203B]";
  return (
    <form onSubmit={go} className="mt-6 max-w-xl space-y-8">
      <fieldset>
        <legend className="text-lg font-bold">Plan</legend>
        {(["leader", "church"] as const).map((p) => (
          <label key={p} className="mt-2 flex cursor-pointer items-start gap-3 py-1">
            <input type="radio" name="plan" checked={plan === p} onChange={() => setPlan(p)} className={`${radio} mt-1`} />
            <span>
              <span className="block text-[17px] font-bold">{about[p].name}</span>
              <span className="block text-[15px] text-[#4A5878]">{about[p].who}</span>
            </span>
          </label>
        ))}
      </fieldset>

      <fieldset>
        <legend className="text-lg font-bold">Pay</legend>
        {(["yearly", "monthly"] as const).map((p) => (
          <label key={p} className="mt-2 flex cursor-pointer items-center gap-3 py-1 text-[17px]">
            <input type="radio" name="period" checked={period === p} onChange={() => setPeriod(p)} className={radio} />
            {p === "yearly" ? "Yearly" : "Monthly"}, {prices[plan][p]}
          </label>
        ))}
      </fieldset>

      {plan === "church" && (
        <fieldset>
          <legend className="text-lg font-bold">Which team</legend>
          {led.map((t) => (
            <label key={t.id} className="mt-2 flex cursor-pointer items-center gap-3 py-1 text-[17px]">
              <input type="radio" name="team" checked={team === t.id} onChange={() => setTeam(t.id)} className={radio} />
              {t.name}
            </label>
          ))}
          <label className="mt-2 flex cursor-pointer items-center gap-3 py-1 text-[17px]">
            <input type="radio" name="team" checked={team === "new"} onChange={() => setTeam("new")} className={radio} />A new team
          </label>
          {team === "new" && (
            <label className="mt-2 block pl-8">
              <span className="block text-[15px] text-[#4A5878]">Team name</span>
              <input
                value={teamName}
                onChange={(e) => setTeamName(e.target.value)}
                maxLength={80}
                required
                className={`mt-1 w-full rounded-xl border-2 border-[#13203B]/20 bg-white px-3 py-2 text-[17px] ${focus}`}
              />
            </label>
          )}
        </fieldset>
      )}

      <div>
        <button
          type="submit"
          disabled={busy}
          className={`rounded-full bg-[#D9480F] px-6 py-3 text-[17px] font-bold text-white hover:bg-[#b93c0b] disabled:opacity-60 ${focus}`}
        >
          {busy ? "Opening checkout…" : "Continue to payment"}
        </button>
        <p className="mt-3 text-[15px] text-[#4A5878]">
          Payment is handled by Stripe. Cancel any time from your account page; the plan runs to the end of what you paid for. Have a code? Enter it on the next page.
        </p>
        {error && (
          <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
            {error}
          </p>
        )}
      </div>
    </form>
  );
}

/** Opens Stripe's page for cards, invoices and cancelling. */
export function ManagePlan() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  async function open() {
    setBusy(true);
    setError("");
    try {
      const { url } = await call<{ url: string }>("/api/v1/purchases/stripe/portal", "POST");
      window.location.assign(url);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't open billing. Try again.");
      setBusy(false);
    }
  }
  return (
    <div className="mt-4">
      <button
        type="button"
        onClick={open}
        disabled={busy}
        className={`rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] disabled:opacity-60 ${focus}`}
      >
        {busy ? "Opening…" : "Manage plan and billing"}
      </button>
      {error && (
        <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
    </div>
  );
}
