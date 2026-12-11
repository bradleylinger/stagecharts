"use client";

import { useMemo, useState, useSyncExternalStore } from "react";
import { featureCount, featureGroups, roles, type Feature, type Role } from "@/lib/features";

const focus = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F]";
type Pick = Role | "all";

const isPick = (v: string | null): v is Pick => roles.some((r) => r.id === v);

// The chosen part lives in the address (?for=band), so other pages can link
// straight to it and the back button keeps it.
const roleEvent = "features:for";
function subscribe(onChange: () => void) {
  window.addEventListener(roleEvent, onChange);
  window.addEventListener("popstate", onChange);
  return () => {
    window.removeEventListener(roleEvent, onChange);
    window.removeEventListener("popstate", onChange);
  };
}
const readRole = () => new URLSearchParams(window.location.search).get("for");

function matches(f: Feature, groupTitle: string, role: Pick, words: string[]) {
  if (role !== "all" && !f.for.includes(role)) return false;
  if (words.length === 0) return true;
  const text = `${f.name} ${f.what} ${f.only ?? ""} ${f.ai ? "ai" : ""} ${groupTitle}`.toLowerCase();
  return words.every((w) => text.includes(w));
}

export function FeatureList() {
  const fromURL = useSyncExternalStore(subscribe, readRole, () => null);
  const role: Pick = isPick(fromURL) ? fromURL : "all";
  const [query, setQuery] = useState("");

  function choose(next: Pick) {
    const url = new URL(window.location.href);
    if (next === "all") url.searchParams.delete("for");
    else url.searchParams.set("for", next);
    window.history.replaceState(null, "", url);
    window.dispatchEvent(new Event(roleEvent));
  }

  const words = useMemo(() => query.toLowerCase().split(/\s+/).filter(Boolean), [query]);
  const groups = useMemo(
    () =>
      featureGroups
        .map((g) => ({ ...g, shown: g.features.filter((f) => matches(f, g.title, role, words)) }))
        .filter((g) => g.shown.length > 0),
    [role, words],
  );
  const shown = groups.reduce((n, g) => n + g.shown.length, 0);
  const filtered = role !== "all" || words.length > 0;
  const roleLabel = roles.find((r) => r.id === role)?.label;

  return (
    <div>
      {/* Filters: sticky from tablet up, so they stay in reach in a long list */}
      <div className="z-10 border-y border-[#13203B]/10 bg-[#F4F6FA]/95 backdrop-blur md:sticky md:top-0">
        <div className="mx-auto flex max-w-6xl flex-col gap-3 px-6 py-3 md:flex-row md:items-center md:justify-between">
          <div role="group" aria-label="Show features for" className="grid grid-cols-2 gap-2 py-1 sm:flex sm:gap-1">
            {roles.map((r) => (
              <button
                key={r.id}
                type="button"
                aria-pressed={role === r.id}
                onClick={() => choose(r.id)}
                className={`h-10 shrink-0 rounded-full px-4 text-[15px] font-bold whitespace-nowrap ring-1 ring-[#13203B]/15 hover:bg-white aria-pressed:bg-[#13203B] aria-pressed:text-white aria-pressed:ring-[#13203B] ${focus}`}
              >
                {r.label}
              </button>
            ))}
          </div>
          <label className="relative block md:w-72">
            <span className="sr-only">Search features</span>
            <svg aria-hidden viewBox="0 0 20 20" className="pointer-events-none absolute top-1/2 left-3.5 h-4 w-4 -translate-y-1/2 text-[#6B7896]" fill="none" stroke="currentColor" strokeWidth="2">
              <circle cx="8.5" cy="8.5" r="5.5" />
              <path d="m13 13 4 4" strokeLinecap="round" />
            </svg>
            <input
              type="search"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder="Try capo, Helix or ATEM"
              className={`h-11 w-full rounded-full bg-white pr-4 pl-10 text-[16px] ring-1 ring-[#13203B]/15 placeholder:text-[#6B7896] ${focus}`}
            />
          </label>
        </div>
      </div>

      <div className="mx-auto max-w-6xl px-6 pt-10 pb-24">
        <p aria-live="polite" className="text-[15px] text-[#4A5878]">
          {filtered
            ? `Showing ${shown} of ${featureCount} features${role !== "all" ? ` for “${roleLabel}”` : ""}${words.length ? ` matching “${query.trim()}”` : ""}.`
            : `${featureCount} features, in ${featureGroups.length} groups.`}
        </p>

        {groups.length === 0 ? (
          <div className="mt-10 max-w-xl border-t-2 border-[#13203B] pt-6">
            <h2 className="text-2xl font-extrabold">Nothing matches &ldquo;{query.trim()}&rdquo;{role !== "all" ? " for that part" : ""}.</h2>
            <p className="mt-2 text-[17px] text-[#4A5878]">Try one word, such as a brand of gear, or search every part.</p>
            <button
              type="button"
              onClick={() => {
                setQuery("");
                choose("all");
              }}
              className={`mt-5 h-11 rounded-full bg-[#13203B] px-5 text-[15px] font-bold text-white hover:bg-[#1f2f52] ${focus}`}
            >
              Show every feature
            </button>
          </div>
        ) : (
          <div className="mt-8 grid gap-12 lg:grid-cols-[13rem_minmax(0,1fr)]">
            {/* Index: where you are in a long list */}
            <nav aria-label="Feature groups" className="hidden lg:block">
              <ul className="sticky top-24 space-y-1 text-[15px]">
                {groups.map((g) => (
                  <li key={g.id}>
                    <a href={`#${g.id}`} className={`flex justify-between gap-3 rounded-md px-2 py-1.5 text-[#33415F] hover:bg-white hover:text-[#13203B] ${focus}`}>
                      <span>{g.title}</span>
                      <span className="text-[#6B7896]">{g.shown.length}</span>
                    </a>
                  </li>
                ))}
              </ul>
            </nav>

            <div className="space-y-16">
              {groups.map((g) => (
                <section key={g.id} id={g.id} aria-labelledby={`${g.id}-title`} className="scroll-mt-6 md:scroll-mt-24">
                  <div className="border-t-2 border-[#13203B] pt-5">
                    <h2 id={`${g.id}-title`} className="text-3xl font-extrabold tracking-tight">
                      {g.title}
                    </h2>
                    <p className="mt-1 text-lg text-[#4A5878]">{g.intro}</p>
                  </div>
                  <ul className="mt-8 grid gap-x-12 gap-y-7 md:grid-cols-2">
                    {g.shown.map((f) => (
                      <li key={f.name}>
                        <h3 className="text-[18px] leading-snug font-bold">{f.name}</h3>
                        <p className="mt-1 text-[16px] leading-relaxed text-[#4A5878]">{f.what}</p>
                        {(f.only || f.ai) && (
                          <p className="mt-1.5 flex flex-wrap gap-x-4 gap-y-1 text-[14px] text-[#6B7896]">
                            {f.only && <span>On {f.only}</span>}
                            {f.ai && <span>Uses your AI key</span>}
                          </p>
                        )}
                      </li>
                    ))}
                  </ul>
                </section>
              ))}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
