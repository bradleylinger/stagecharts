"use client";

import { useState } from "react";
import { demoSet } from "@/lib/demo-songs";
import styles from "./a.module.css";

type Song = (typeof demoSet)[number];

const stations: { id: string; who: string; gear: string; area: string; status: (s: Song, n: number) => string }[] = [
  { id: "drums", who: "Drums", gear: "In-ear click", area: "md:col-start-2 md:row-start-1", status: (s) => `Count-in at ${s.bpm} BPM` },
  { id: "keys", who: "Keys", gear: "iPad and pads", area: "md:col-start-1 md:row-start-1", status: (s) => `Pad in ${s.key}` },
  { id: "bass", who: "Bass", gear: "iPad", area: "md:col-start-3 md:row-start-1", status: (s) => `Page one of ${s.title}` },
  { id: "guitar", who: "Guitar", gear: "Line 6 Helix", area: "md:col-start-1 md:row-start-2", status: (_s, n) => `Preset ${String(n + 1).padStart(2, "0")}A loaded` },
  { id: "leader", who: "Worship leader", gear: "iPad, leading", area: "md:col-start-2 md:row-start-2", status: (s) => `${s.title}, key of ${s.key}` },
  { id: "vocals", who: "Vocals", gear: "iPhone", area: "md:col-start-3 md:row-start-2", status: (s) => `Words for ${s.title}` },
];

const house: typeof stations = [
  { id: "foh", who: "Front of house", gear: "Behringer X32", area: "", status: (_s, n) => `Scene ${n + 1} recalled, pad faded in` },
  { id: "lyrics", who: "Lyrics", gear: "ProPresenter", area: "", status: (s) => `${s.title}, verse 1 ready` },
  { id: "video", who: "Stream", gear: "Blackmagic ATEM", area: "", status: () => "Wide shot on program" },
];

/** A top-down stage plot. One press of Next song and every station shows what it just did. */
export function StagePlot() {
  const [n, setN] = useState(1);
  const song = demoSet[n];
  const next = () => setN((i) => (i + 1) % demoSet.length);

  const card = (s: (typeof stations)[number], i: number) => (
    <div
      key={`${s.id}-${n}`}
      className={`${s.area} ${styles.fired} rounded-2xl p-4`}
      style={{ animationDelay: `${120 + i * 140}ms` }}
    >
      <p className="font-semibold text-white">{s.who}</p>
      <p className="text-sm text-[#9AA3BD]">{s.gear}</p>
      <p className="mt-3 text-[15px] text-[#F2B661]" aria-live="polite">{s.status(song, n)}</p>
    </div>
  );

  return (
    <div className="grid gap-10 lg:grid-cols-[minmax(0,1fr)_minmax(0,2fr)] lg:gap-16">
      <div className="lg:pt-6">
        <h2 className="font-[family-name:var(--font-archivo)] text-4xl leading-[1] font-extrabold tracking-tight text-white [font-stretch:120%] md:text-5xl">
          One tap. The whole stage follows.
        </h2>
        <p className="mt-5 max-w-sm text-lg text-[#C3CAE0]">
          The leader moves to the next song. The chart, the key, the click, the pad, the guitar preset, the mixer scene, the lyrics and the cameras all move with it.
        </p>
        <button
          type="button"
          onClick={next}
          className="mt-8 inline-flex h-12 items-center rounded-full bg-[#F2B661] px-6 font-semibold text-[#0E1530] transition hover:brightness-105 focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#F2B661]"
        >
          Next song: {demoSet[(n + 1) % demoSet.length].title}
        </button>
        <p className="mt-3 text-sm text-[#7E88A6]">Now playing {song.title} in {song.key}.</p>
      </div>

      <div>
        <div className="relative rounded-[2rem] border border-white/10 bg-[#0a1027] p-4 md:p-6">
          <p className="mb-4 text-sm text-[#7E88A6]">Stage</p>
          <div className="grid grid-cols-2 gap-3 md:grid-cols-3 md:grid-rows-2">{stations.map(card)}</div>
          <div className="mx-auto mt-6 h-3 w-2/3 rounded-b-full border-x border-b border-white/10" aria-hidden />
        </div>
        <p className="mt-6 mb-3 text-sm text-[#7E88A6]">The booth</p>
        <div className="grid gap-3 sm:grid-cols-3">{house.map((s, i) => card(s, i + stations.length))}</div>
      </div>
    </div>
  );
}
