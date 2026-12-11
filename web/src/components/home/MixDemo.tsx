"use client";

import { useState } from "react";
import styles from "./home.module.css";

type Moment = "song" | "speaking";

// Fader positions in dB for each moment. The assistant moves them slowly, within limits.
const channels: { name: string; song: number; speaking: number; lead?: boolean }[] = [
  { name: "Kick", song: -8, speaking: -20 },
  { name: "Bass", song: -9, speaking: -21 },
  { name: "Keys", song: -11, speaking: -18 },
  { name: "Guitar", song: -10, speaking: -24 },
  { name: "Vocal 1", song: -9, speaking: -30 },
  { name: "Vocal 2", song: -5, speaking: -30, lead: true },
  { name: "Pastor", song: -45, speaking: -4 },
];

const toPercent = (db: number) => Math.max(0, Math.min(100, ((db + 50) / 60) * 100));

const moments: { id: Moment; label: string; says: string }[] = [
  { id: "song", label: "Be Thou My Vision", says: "Vocal 2 leads this song, so it sits 4 dB above the band. The pastor’s mic waits underneath." },
  { id: "speaking", label: "Someone’s speaking", says: "The music comes down under the voice, and the speaker comes up. Nobody touched a fader." },
];

/** A fader bank the mix assistant is driving. */
export function MixDemo() {
  const [moment, setMoment] = useState<Moment>("song");
  const current = moments.find((m) => m.id === moment)!;

  return (
    <div className="rounded-2xl bg-white/[0.06] p-5 ring-1 ring-white/10 sm:p-7">
      <div role="group" aria-label="What’s happening in the service" className="flex flex-wrap gap-2">
        {moments.map((m) => (
          <button
            key={m.id}
            type="button"
            onClick={() => setMoment(m.id)}
            aria-pressed={m.id === moment}
            className={`rounded-full px-4 py-2 text-[15px] font-bold transition-colors focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#FFB38F] ${
              m.id === moment ? "bg-white text-[#13203B]" : "bg-white/10 text-white hover:bg-white/20"
            }`}
          >
            {m.label}
          </button>
        ))}
      </div>

      <div className="mt-7 grid grid-cols-7 gap-1.5 sm:gap-3" aria-hidden>
        {channels.map((c) => {
          const db = c[moment];
          const isLead = c.lead && moment === "song";
          return (
            <div key={c.name} className="flex flex-col items-center">
              <div className="relative h-52 w-full max-w-12 rounded-lg bg-black/25">
                <div className="absolute inset-y-3 left-1/2 w-1 -translate-x-1/2 rounded-full bg-white/15" />
                <div
                  className={`absolute left-1/2 h-7 w-[70%] -translate-x-1/2 translate-y-1/2 rounded-[5px] ${styles.fader} ${
                    isLead ? "bg-[#FFB38F]" : "bg-white"
                  }`}
                  style={{ bottom: `calc(0.75rem + (100% - 1.5rem) * ${toPercent(db) / 100})` }}
                >
                  <div className="absolute inset-x-1 top-1/2 h-px bg-black/40" />
                </div>
              </div>
              <p className={`mt-2 text-center text-[12px] leading-tight font-bold sm:text-[13px] ${isLead ? "text-[#FFB38F]" : "text-white/80"}`}>
                {c.name}
              </p>
              <p className="text-[11px] text-white/45 tabular-nums sm:text-[12px]">{db > 0 ? `+${db}` : db}</p>
            </div>
          );
        })}
      </div>

      <p className="mt-6 min-h-[3.5rem] text-[17px] leading-relaxed text-white/85" aria-live="polite">
        {current.says}
      </p>
    </div>
  );
}
