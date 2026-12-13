"use client";

import { useState } from "react";
import { call } from "@/components/account/call";
import { focus } from "@/components/site/SiteChrome";

export type StripeStatusView = {
  configured: boolean;
  mode?: "test" | "live";
  prices?: { lookupKey: string; ok: boolean }[];
  webhook?: boolean;
  portal?: boolean;
} | null;

/** What's set up in Stripe, and a button that makes whatever's missing. */
export function OwnerStripe({ initial }: { initial: StripeStatusView }) {
  const [s, setS] = useState(initial);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function setUp() {
    setBusy(true);
    setError("");
    try {
      setS(await call("/api/admin/stripe", "POST"));
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't set up Stripe.");
    } finally {
      setBusy(false);
    }
  }

  if (!s) return <p className="mt-2 text-[17px] text-[#B42318]">Couldn&rsquo;t reach Stripe just now.</p>;
  if (!s.configured) return <p className="mt-2 text-[17px] text-[#4A5878]">Stripe isn&rsquo;t connected to this project.</p>;
  const rows = [
    { name: "Prices", ok: Boolean(s.prices?.every((p) => p.ok)), message: `${s.prices?.filter((p) => p.ok).length ?? 0} of 4: Leader and Church team, monthly and yearly.` },
    { name: "Payment notices", ok: Boolean(s.webhook), message: s.webhook ? "Stripe tells the site about payments, renewals and cancellations." : "Not set up." },
    { name: "Billing page", ok: Boolean(s.portal), message: s.portal ? "Buyers can change cards, see invoices and cancel." : "Not set up." },
  ];
  const ready = rows.every((r) => r.ok);
  return (
    <div>
      <p className="mt-2 text-[15px] font-bold text-[#4A5878]">
        {s.mode === "live" ? "Live: real payments." : "Test mode: use Stripe's test cards (4242 4242 4242 4242, any future date and code). No real money moves."}
      </p>
      <ul className="mt-2 divide-y divide-[#13203B]/10">
        {rows.map((r) => (
          <li key={r.name} className="flex items-baseline gap-3 py-3">
            <span aria-hidden className={`size-3 shrink-0 rounded-full ${r.ok ? "bg-[#2F6B3A]" : "bg-[#B42318]"}`} />
            <span>
              <span className="block text-lg font-bold">{r.name}</span>
              <span className="block text-[15px] text-[#4A5878]">{r.message}</span>
            </span>
          </li>
        ))}
      </ul>
      {!ready && (
        <button
          type="button"
          onClick={setUp}
          disabled={busy}
          className={`mt-3 rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] disabled:opacity-60 ${focus}`}
        >
          {busy ? "Setting up…" : "Set up what's missing"}
        </button>
      )}
      {error && (
        <p role="alert" className="mt-3 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
    </div>
  );
}
