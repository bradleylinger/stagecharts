"use client";

import Link from "next/link";
import { useMemo, useState, type ReactNode } from "react";

export type SearchEntry = { slug: string; title: string; group: string; summary: string; text: string };

const focus = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F]";

/** A search box over every article; with nothing typed it shows `children` (the full index). */
export function HelpSearch({ entries, children }: { entries: SearchEntry[]; children: ReactNode }) {
  const [query, setQuery] = useState("");
  const words = useMemo(() => query.toLowerCase().split(/\s+/).filter(Boolean), [query]);
  const results = useMemo(
    () =>
      words.length === 0
        ? []
        : entries
            .filter((e) => words.every((w) => e.text.includes(w)))
            // titles that match first
            .sort((a, b) => Number(words.every((w) => b.title.toLowerCase().includes(w))) - Number(words.every((w) => a.title.toLowerCase().includes(w)))),
    [entries, words],
  );

  return (
    <div>
      <label className="relative block max-w-2xl">
        <span className="sr-only">Search help</span>
        <svg aria-hidden viewBox="0 0 20 20" className="pointer-events-none absolute top-1/2 left-5 h-5 w-5 -translate-y-1/2 text-[#6B7896]" fill="none" stroke="currentColor" strokeWidth="2">
          <circle cx="8.5" cy="8.5" r="5.5" />
          <path d="m13 13 4 4" strokeLinecap="round" />
        </svg>
        <input
          type="search"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="Search help, such as capo, pedal or Planning Center"
          className={`h-14 w-full rounded-full bg-white pr-5 pl-13 text-[17px] shadow-[0_1px_2px_rgba(19,32,59,0.06)] ring-1 ring-[#13203B]/15 placeholder:text-[#6B7896] ${focus}`}
        />
      </label>

      {words.length > 0 ? (
        <div className="mt-10">
          <p aria-live="polite" className="text-[15px] text-[#4A5878]">
            {results.length === 0
              ? `Nothing matches “${query.trim()}”. Try one word, or the name of a button in the app.`
              : `${results.length} ${results.length === 1 ? "article" : "articles"} for “${query.trim()}”.`}
          </p>
          <ul className="mt-6 max-w-3xl divide-y divide-[#13203B]/10 border-y border-[#13203B]/10">
            {results.map((r) => (
              <li key={r.slug}>
                <Link href={`/help/${r.slug}`} className={`block py-4 hover:bg-white ${focus}`}>
                  <span className="block text-lg font-bold">{r.title}</span>
                  <span className="mt-0.5 line-clamp-2 block text-[15px] text-[#4A5878]">{r.group}: {r.summary}</span>
                </Link>
              </li>
            ))}
          </ul>
        </div>
      ) : (
        children
      )}
    </div>
  );
}
