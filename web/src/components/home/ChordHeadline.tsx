"use client";

import { useState } from "react";
import { interval, parseLine, transposeChord } from "@/lib/chords";

const LINES = ["[G]Lead the [C]song.", "We’ll [Em]run the [D]rest."];
const KEY_CHOICES = ["E", "F", "G", "A", "Bb", "C", "D"];

/** The headline is a chord chart. Pick a key and its chords move. */
export function ChordHeadline({ picker = true }: { picker?: boolean }) {
  const [key, setKey] = useState("G");
  const shift = interval("G", key);

  return (
    <div>
      <h1 className="text-[clamp(2.6rem,7vw,6.25rem)] leading-[1.02] font-extrabold tracking-[-0.03em] text-[#13203B]">
        {LINES.map((line) => (
          <span key={line} className="flex flex-wrap items-end">
            {parseLine(line).map((seg, i) => (
              <span key={i} className="inline-flex flex-col">
                <span
                  className="text-[0.36em] leading-none font-bold tracking-normal text-[#D9480F]"
                  aria-hidden
                >
                  {seg.chord ? transposeChord(seg.chord, shift, key) : " "}
                </span>
                <span style={{ whiteSpace: "pre" }}>{seg.text}</span>
              </span>
            ))}
          </span>
        ))}
      </h1>

      {picker && (
        <div className="mt-8 flex flex-wrap items-center gap-3 text-[15px] text-[#4A5878]">
          <span>This headline is a chart. Change its key:</span>
          <div
            role="group"
            aria-label="Key"
            className="flex gap-1 rounded-full bg-[#E9EDF4] p-1"
          >
            {KEY_CHOICES.map((k) => (
              <button
                key={k}
                type="button"
                onClick={() => setKey(k)}
                aria-pressed={k === key}
                className={`h-9 min-w-9 rounded-full px-2 font-bold transition-colors focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F] ${
                  k === key
                    ? "bg-white text-[#D9480F] shadow-sm"
                    : "text-[#13203B] hover:bg-white/60"
                }`}
              >
                {k}
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
