"use client";

import { useState } from "react";
import { ChartLines } from "@/components/chart/ChartLines";
import { interval, transposeKey } from "@/lib/chords";
import { amazingGrace, demoSet } from "@/lib/demo-songs";

const KEY_CHOICES = ["F", "G", "A", "Bb", "C", "D"];

/** The hero's iPad: the Perform view, with a key and capo that really transpose the chart. */
export function StageIPad() {
  const [key, setKey] = useState("G");
  const [capo, setCapo] = useState(0);
  const shapes = transposeKey(key, -capo);
  const shift = interval(amazingGrace.key, key) - capo;

  return (
    <figure className="relative">
      <div className="rounded-[2.4rem] bg-[#04060e] p-[14px] shadow-[0_40px_120px_-30px_rgba(242,182,97,0.35)] ring-1 ring-white/10">
        <div className="grid aspect-[4/3] grid-cols-[32%_1fr] overflow-hidden rounded-[1.7rem] bg-white text-[13px]">
          <aside className="flex flex-col bg-[#121a33] p-4 text-[#c9d0e3]">
            <p className="text-[11px] text-[#8e98b6]">Sunday 9:00</p>
            <p className="mb-4 font-semibold text-white">Morning service</p>
            <ol className="space-y-1">
              {demoSet.map((s) => {
                const current = s.title === amazingGrace.title;
                return (
                  <li
                    key={s.title}
                    className={`flex items-baseline justify-between gap-2 rounded-lg px-2 py-1.5 ${current ? "bg-white/10 text-white" : ""}`}
                  >
                    <span className="truncate">{s.title}</span>
                    <span className={current ? "font-semibold text-[#F2B661]" : "text-[#8e98b6]"}>{current ? key : s.key}</span>
                  </li>
                );
              })}
            </ol>
            <p className="mt-auto text-[11px] text-[#8e98b6]">3 band iPads following</p>
          </aside>

          <div className="relative flex min-h-0 flex-col text-[#171B28]">
            <header className="flex items-center justify-between gap-3 border-b border-black/10 px-5 py-3">
              <div className="min-w-0">
                <p className="truncate font-semibold">{amazingGrace.title}</p>
                <p className="text-[11px] text-black/50">{amazingGrace.bpm} BPM, {amazingGrace.time}</p>
              </div>
              <div className="flex items-center gap-2 text-[12px]">
                <span className="rounded-full bg-black/5 px-2.5 py-1">Key {key}</span>
                {capo > 0 && <span className="rounded-full bg-[#FF6A2B]/10 px-2.5 py-1 font-semibold text-[#d4521a]">Capo {capo}</span>}
              </div>
            </header>
            <div className="min-h-0 flex-1 overflow-hidden px-5 pt-3 [mask-image:linear-gradient(to_bottom,black_80%,transparent)]">
              <ChartLines
                song={amazingGrace}
                shift={shift}
                spellKey={shapes}
                sections={2}
                sectionClass="mb-1 text-[11px] font-semibold text-black/45"
                chordClass="text-[12px] font-bold text-[#d4521a]"
                lyricClass="text-[14px] leading-tight"
              />
            </div>
            <footer className="flex items-center justify-between bg-[#121a33] px-5 py-2.5 text-[12px] text-white">
              <span className="text-[#8e98b6]">Next</span>
              <span className="font-semibold">Be Thou My Vision</span>
              <span className="text-[#F2B661]">Eb</span>
            </footer>
          </div>
        </div>
      </div>

      <figcaption className="mt-6 flex flex-wrap items-center gap-x-5 gap-y-3 text-sm text-[#9AA3BD]">
        <span>Try it. Pick a key:</span>
        <div role="group" aria-label="Key" className="flex gap-1">
          {KEY_CHOICES.map((k) => (
            <button
              key={k}
              type="button"
              onClick={() => setKey(k)}
              aria-pressed={k === key}
              className={`h-9 min-w-9 rounded-full px-2 font-semibold transition-colors focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#F2B661] ${
                k === key ? "bg-[#F2B661] text-[#0E1530]" : "bg-white/5 text-white hover:bg-white/10"
              }`}
            >
              {k}
            </button>
          ))}
        </div>
        <label className="flex items-center gap-2">
          Capo
          <select
            value={capo}
            onChange={(e) => setCapo(Number(e.target.value))}
            className="h-9 rounded-full bg-white/5 px-3 text-white focus-visible:outline-2 focus-visible:outline-[#F2B661]"
          >
            {[0, 1, 2, 3, 4, 5].map((c) => (
              <option key={c} value={c} className="text-black">
                {c === 0 ? "None" : `${c} (${transposeKey(key, -c)} shapes)`}
              </option>
            ))}
          </select>
        </label>
      </figcaption>
    </figure>
  );
}
