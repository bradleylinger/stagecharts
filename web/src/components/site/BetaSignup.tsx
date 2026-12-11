"use client";

import { useState, type FormEvent } from "react";
import { brand } from "@/lib/brand";

const focus = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F]";
const field = `h-13 rounded-full bg-white px-5 text-[17px] ring-1 ring-[#13203B]/20 ${focus}`;

const roleOptions = [
  { id: "lead", label: "I lead worship" },
  { id: "band", label: "I play in the band" },
  { id: "booth", label: "I run the booth" },
  { id: "other", label: "Something else" },
];

type State = { kind: "idle" } | { kind: "sending" } | { kind: "done" } | { kind: "error"; message: string };

export function BetaSignup() {
  const [state, setState] = useState<State>({ kind: "idle" });

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = new FormData(e.currentTarget);
    setState({ kind: "sending" });
    try {
      const res = await fetch("/api/beta", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ email: form.get("email"), role: form.get("role"), website: form.get("website") }),
      });
      if (res.ok) return setState({ kind: "done" });
      const data = await res.json().catch(() => ({}));
      setState({ kind: "error", message: data.error ?? "That didn’t go through. Try again in a minute." });
    } catch {
      setState({ kind: "error", message: "That didn’t go through. Check your connection and try again." });
    }
  }

  if (state.kind === "done") {
    return (
      <div role="status" className="max-w-xl">
        <p className="text-2xl font-extrabold">You&rsquo;re on the list.</p>
        <p className="mt-2 text-[17px] text-[#4A5878]">
          We&rsquo;ll email you the beta links and news as it grows. Ready now?{" "}
          <a href={brand.testFlightURL} className={`font-bold text-[#13203B] underline underline-offset-4 ${focus}`}>Get the beta on iPad or iPhone</a>.
        </p>
      </div>
    );
  }

  return (
    <form onSubmit={submit} className="max-w-3xl" noValidate={false}>
      <div className="flex flex-col gap-3 md:flex-row">
        <label className="flex-1">
          <span className="sr-only">Email</span>
          <input name="email" type="email" required autoComplete="email" placeholder="Your email" className={`${field} w-full`} />
        </label>
        <label>
          <span className="sr-only">What you do on Sunday</span>
          <select name="role" defaultValue="lead" className={`${field} w-full pr-10 md:w-auto`}>
            {roleOptions.map((r) => (
              <option key={r.id} value={r.id}>{r.label}</option>
            ))}
          </select>
        </label>
        {/* Hidden from people; bots fill it in */}
        <label className="absolute -left-[9999px] h-px w-px overflow-hidden" aria-hidden>
          Website
          <input name="website" type="text" tabIndex={-1} autoComplete="off" />
        </label>
        <button
          type="submit"
          disabled={state.kind === "sending"}
          className={`h-13 shrink-0 rounded-full bg-[#D9480F] px-7 text-lg font-bold text-white hover:bg-[#c23f0c] disabled:opacity-60 ${focus}`}
        >
          {state.kind === "sending" ? "Signing up…" : "Sign up"}
        </button>
      </div>
      <p aria-live="polite" className={`mt-3 text-[15px] ${state.kind === "error" ? "font-bold text-[#B23A0A]" : "text-[#6B7896]"}`}>
        {state.kind === "error" ? state.message : `Only email about ${brand.name}. Leave any time.`}
      </p>
    </form>
  );
}
