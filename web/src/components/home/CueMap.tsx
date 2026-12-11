"use client";

import { useLayoutEffect, useRef, useState } from "react";
import { demoSet } from "@/lib/demo-songs";
import styles from "./home.module.css";

type Node = { id: string; name: string; detail: string };

const inputs: Node[] = [
  { id: "pco", name: "Planning Center", detail: "Sunday’s plan, songs and keys" },
  { id: "songselect", name: "SongSelect", detail: "Chord sheets in any key" },
];

// Who sings lead and which camera opens each song: set once in the plan.
const leads = ["Vocal 1", "Vocal 2", "Vocal 1", "Vocal 3", "Vocal 2"];
const cameras = [1, 2, 1, 2, 3];

function outputsFor(i: number): Node[] {
  const song = demoSet[i];
  return [
    { id: "band", name: "Band iPads and phones", detail: `${song.title}, key of ${song.key}` },
    { id: "click", name: "Click and pad", detail: `${song.bpm} BPM, pad in ${song.key}` },
    { id: "tracks", name: "Backing tracks", detail: `Song ${i + 1} cued in Playback` },
    { id: "helix", name: "Helix", detail: `Snapshot ${i + 1}, guitar EQ set` },
    { id: "mixer", name: "Mixer", detail: `Lead vocal: ${leads[i]}` },
    { id: "lyrics", name: "ProPresenter", detail: `${song.title} ready, off screen` },
    { id: "cameras", name: "ATEM switcher", detail: `Camera ${cameras[i]} on preview` },
  ];
}

type Wire = { id: string; d: string; out: boolean };

/** The service as a signal flow: press the footswitch and watch the cue reach every device. */
export function CueMap() {
  const [song, setSong] = useState(1);
  const [presses, setPresses] = useState(0);
  const [wires, setWires] = useState<Wire[]>([]);
  const box = useRef<HTMLDivElement>(null);
  const nodes = useRef<Record<string, HTMLElement | null>>({});
  const outputs = outputsFor(song);
  const next = demoSet[(song + 1) % demoSet.length];

  useLayoutEffect(() => {
    const el = box.current;
    if (!el) return;
    const measure = () => {
      const b = el.getBoundingClientRect();
      const c = nodes.current.center?.getBoundingClientRect();
      if (!c) return;
      const mid = (r: DOMRect) => r.top + r.height / 2 - b.top;
      const curve = (x1: number, y1: number, x2: number, y2: number) => {
        const dx = (x2 - x1) * 0.5;
        return `M${x1},${y1} C${x1 + dx},${y1} ${x2 - dx},${y2} ${x2},${y2}`;
      };
      const list: Wire[] = [];
      for (const id of ["pco", "songselect", "pedal"]) {
        const r = nodes.current[id]?.getBoundingClientRect();
        if (r) list.push({ id, out: false, d: curve(r.right - b.left, mid(r), c.left - b.left, mid(c)) });
      }
      for (const o of outputsFor(0)) {
        const r = nodes.current[o.id]?.getBoundingClientRect();
        if (r) list.push({ id: o.id, out: true, d: curve(c.right - b.left, mid(c), r.left - b.left, mid(r)) });
      }
      setWires(list);
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  const press = () => {
    setSong((s) => (s + 1) % demoSet.length);
    setPresses((p) => p + 1);
  };

  const card = "rounded-xl bg-white px-4 py-3 ring-1 ring-[#13203B]/10";
  const fired = presses > 0;

  return (
    <div className="rounded-3xl bg-[#E9EDF4] p-4 sm:p-6 lg:p-8">
      <div ref={box} className="relative grid gap-6 lg:grid-cols-[14rem_minmax(0,1fr)_17rem] lg:gap-x-20">
        {/* Wires (wide screens only) */}
        <svg aria-hidden className="pointer-events-none absolute inset-0 hidden h-full w-full lg:block" fill="none">
          {wires.map((w, i) => (
            <path
              key={`${w.id}-${w.out ? presses : w.id === "pedal" ? presses : 0}`}
              d={w.d}
              pathLength={1}
              stroke={w.out || w.id === "pedal" ? "#D9480F" : "#13203B"}
              strokeOpacity={w.out || w.id === "pedal" ? 0.9 : 0.25}
              strokeWidth={2}
              strokeLinecap="round"
              className={fired && (w.out || w.id === "pedal") ? styles.draw : undefined}
              style={{ ["--delay" as string]: w.out ? `${0.35 + i * 0.06}s` : "0s" }}
            />
          ))}
        </svg>

        {/* Inputs */}
        <div className="flex flex-col justify-center gap-3">
          <p className="text-[15px] font-bold text-[#4A5878]">In</p>
          {inputs.map((n) => (
            <div key={n.id} ref={(el) => { nodes.current[n.id] = el; }} className={card}>
              <p className="font-bold">{n.name}</p>
              <p className="text-[14px] text-[#4A5878]">{n.detail}</p>
            </div>
          ))}
          <button
            type="button"
            ref={(el) => { nodes.current.pedal = el; }}
            onClick={press}
            className="group rounded-xl bg-[#D9480F] px-4 py-3 text-left text-white shadow-[0_10px_24px_-10px_rgba(217,72,15,0.8)] transition-transform hover:bg-[#c23f0c] active:translate-y-0.5 focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#D9480F]"
          >
            <span className="block font-bold">Footswitch A</span>
            <span className="block text-[14px] text-white/85">Press it: next song</span>
          </button>
        </div>

        {/* The leader's iPad */}
        <div className="flex items-center">
          <div
            ref={(el) => { nodes.current.center = el; }}
            className="w-full rounded-[1.75rem] bg-[#13203B] p-2.5 shadow-[0_24px_60px_-24px_rgba(19,32,59,0.6)]"
          >
            <div className="rounded-[1.25rem] bg-white px-5 py-5">
              <p className="text-[14px] text-[#6B7896]">Leader&rsquo;s iPad, song {song + 1} of {demoSet.length}</p>
              <p className="mt-1 text-2xl leading-tight font-extrabold" aria-live="polite">{demoSet[song].title}</p>
              <p className="mt-1 text-[15px] font-bold text-[#D9480F]">
                Key of {demoSet[song].key}, {demoSet[song].bpm} BPM
              </p>
              <div className="mt-4 space-y-2" aria-hidden>
                {[92, 70, 84, 58].map((w, i) => (
                  <div key={i} className="h-2 rounded-full bg-[#E9EDF4]" style={{ width: `${w}%` }} />
                ))}
              </div>
              <p className="mt-5 flex items-center justify-between rounded-lg bg-[#13203B] px-3 py-2 text-[14px] text-white">
                <span className="text-white/60">Next</span>
                <span className="truncate px-2 font-bold">{next.title}</span>
                <span className="font-bold text-[#FFB38F]">{next.key}</span>
              </p>
            </div>
          </div>
        </div>

        {/* Outputs */}
        <div className="flex flex-col gap-2">
          <p className="text-[15px] font-bold text-[#4A5878]">Out, the moment the song opens</p>
          <div className="grid grid-cols-2 gap-2 lg:grid-cols-1">
            {outputs.map((n, i) => (
              <div
                key={`${n.id}-${presses}`}
                ref={(el) => { nodes.current[n.id] = el; }}
                className={`${card} py-2 ${fired ? styles.received : ""}`}
                style={{ ["--delay" as string]: `${0.75 + i * 0.06}s` }}
              >
                <p className="text-[15px] font-bold">{n.name}</p>
                <p className="text-[14px] text-[#4A5878]">{n.detail}</p>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
