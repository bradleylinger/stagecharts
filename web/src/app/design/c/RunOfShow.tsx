"use client";

import { useState } from "react";
import { demoSet } from "@/lib/demo-songs";
import styles from "./c.module.css";

type Song = (typeof demoSet)[number];

const lanes: { name: string; cue: (s: Song, i: number) => string }[] = [
  { name: "Charts", cue: (s) => `${s.title}, ${s.key}` },
  { name: "Click and pad", cue: (s) => `${s.bpm} BPM, pad in ${s.key}` },
  { name: "Guitar", cue: (_s, i) => `Helix ${String(i + 1).padStart(2, "0")}A` },
  { name: "Mixer", cue: (_s, i) => `X32 scene ${i + 1}` },
  { name: "Lyrics", cue: () => "ProPresenter, verse 1" },
  { name: "Cameras", cue: (_s, i) => (i % 2 ? "ATEM cam 2, wide" : "ATEM cam 1, leader") },
];

/** The set as a run of show: songs across, cue lanes down. Go fires the next column. */
export function RunOfShow() {
  const [live, setLive] = useState(1);
  const go = () => setLive((i) => (i + 1) % demoSet.length);

  return (
    <div>
      <div className="mb-4 flex flex-wrap items-center justify-between gap-4">
        <p className="text-[15px] text-[#8A94A7]">
          <span className="text-white">Sunday 9:00</span>, {demoSet.length} songs, {demoSet.reduce((t, s) => t + s.minutes, 0)} minutes
        </p>
        <button
          type="button"
          onClick={go}
          className="inline-flex h-12 items-center gap-3 rounded-md bg-[#FF453A] px-6 font-[family-name:var(--font-barlow-condensed)] text-xl font-semibold tracking-wide text-white hover:brightness-110 focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#FF453A]"
        >
          Go: {demoSet[(live + 1) % demoSet.length].title}
        </button>
      </div>

      <div className="overflow-x-auto rounded-lg ring-1 ring-[#2A3342]">
        <table className="w-full min-w-[56rem] border-collapse text-left text-[14px]">
          <thead>
            <tr>
              <th scope="col" className="w-36 bg-[#161B24] p-3 font-normal text-[#8A94A7]">Cue lane</th>
              {demoSet.map((s, i) => {
                const state = i === live ? "live" : i === (live + 1) % demoSet.length ? "next" : "";
                return (
                  <th
                    key={s.title}
                    scope="col"
                    className={`border-t-4 bg-[#161B24] p-3 align-bottom ${state === "live" ? "border-[#FF453A]" : state === "next" ? "border-[#30D158]" : "border-transparent"}`}
                  >
                    <span className={`block text-[12px] ${state === "live" ? "text-[#FF6B62]" : state === "next" ? "text-[#4BE27A]" : "text-[#5D677B]"}`}>
                      {state === "live" ? "On air" : state === "next" ? "Next" : `Song ${i + 1}`}
                    </span>
                    <span className="font-semibold text-white">{s.title}</span>
                  </th>
                );
              })}
            </tr>
          </thead>
          <tbody>
            {lanes.map((lane, row) => (
              <tr key={lane.name} className="border-t border-[#2A3342]">
                <th scope="row" className="bg-[#161B24] p-3 font-normal text-[#AEB6C6]">{lane.name}</th>
                {demoSet.map((s, i) => (
                  <td
                    key={`${s.title}-${i === live ? live : "x"}`}
                    className={`p-3 ${i === live ? `${styles.fire} bg-[#FF453A]/10 text-white` : i < live ? "text-[#5D677B]" : "text-[#AEB6C6]"}`}
                    style={i === live ? { animationDelay: `${row * 110}ms` } : undefined}
                  >
                    {lane.cue(s, i)}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="sr-only" aria-live="polite">On air: {demoSet[live].title}</p>
    </div>
  );
}
