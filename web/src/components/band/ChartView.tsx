"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState } from "react";
import { withNotes, type StickyNote } from "@/lib/chart-notes";
import { PracticePlayer, type PlayerTrack } from "@/components/band/PracticePlayer";

type View = { size: number; dark: boolean; chords: boolean; capo: Record<string, number> };

export type ChartProps = {
  songID: string;
  title: string;
  /** Chart HTML with chords by capo ([0] = no capo), already cleaned on the server. */
  chords: string[];
  words: string | null;
  notes: StickyNote[];
  pdfURL: string | null;
  /** The song is a PDF that hasn't reached the website. */
  pdfMissing?: boolean;
  view: View;
  back: { href: string; label: string };
  prev: string | null;
  next: string | null;
  /** "2 of 5" */
  position: string;
  /** Practice tracks that reached the website, if any. */
  tracks?: PlayerTrack[];
};

const focusRing = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F]";

/** A song on the band pages: the bar with each person's own capo, chords, size and dark mode, then the chart. */
export function ChartView(p: ChartProps) {
  const router = useRouter();
  const [view, setView] = useState(p.view);
  const pending = useRef<Record<string, unknown>>({});
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  // Settings follow the person to their other devices; saved half a second after the last change.
  function change(patch: Partial<Omit<View, "capo">> & { capo?: number }) {
    setView((v) => {
      const { capo, ...rest } = patch;
      return { ...v, ...rest, capo: capo === undefined ? v.capo : { ...v.capo, [p.songID]: capo } };
    });
    const { capo, ...rest } = patch;
    pending.current = { ...pending.current, ...rest, ...(capo === undefined ? {} : { capo: { ...(pending.current.capo as object), [p.songID]: capo } }) };
    if (timer.current) clearTimeout(timer.current);
    timer.current = setTimeout(() => {
      const body = pending.current;
      pending.current = {};
      fetch("/api/v1/me/band-view", { method: "PATCH", headers: { "content-type": "application/json" }, body: JSON.stringify(body), keepalive: true }).catch(() => {});
    }, 500);
  }

  // Left and right arrow keys move through the set, like turning pages.
  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.metaKey || e.ctrlKey || e.altKey || (e.target as HTMLElement).closest("input, select, textarea")) return;
      if (e.key === "ArrowRight" && p.next) router.push(p.next);
      if (e.key === "ArrowLeft" && p.prev) router.push(p.prev);
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [p.next, p.prev, router]);

  const capo = Math.min(view.capo[p.songID] ?? 0, Math.max(p.chords.length - 1, 0));
  const showChords = view.chords && p.chords.length > 0;
  const html = useMemo(() => {
    const base = showChords ? p.chords[capo] : (p.words ?? p.chords[0] ?? null);
    return base ? withNotes(base, p.notes) : null;
  }, [showChords, capo, p.chords, p.words, p.notes]);

  const dark = view.dark;
  const bar = dark ? "bg-[#1c1c1e] border-white/15 text-[#f2f2f2]" : "bg-white border-[#13203B]/10 text-[#13203B]";
  const control = `rounded-lg border px-3 py-1.5 text-[15px] font-bold ${focusRing} ${
    dark ? "border-white/25 bg-[#2c2c2e] text-[#f2f2f2]" : "border-[#13203B]/20 bg-white text-[#13203B]"
  }`;
  const on = "!border-[#D9480F] !bg-[#D9480F] !text-white";

  return (
    <div className={`flex min-h-screen flex-1 flex-col ${dark ? "bg-black text-[#f2f2f2]" : "bg-white text-[#13203B]"}`}>
      <div className={`sticky top-0 z-10 border-b ${bar}`}>
        <div className="mx-auto flex w-full max-w-4xl flex-wrap items-center gap-x-3 gap-y-2 px-4 py-2">
          <Link href={p.back.href} className={`min-w-0 max-w-[14rem] truncate text-[15px] font-bold text-[#D9480F] hover:underline ${focusRing}`}>
            &larr; {p.back.label}
          </Link>
          <span className="text-[13px] opacity-70">{p.position}</span>
          <div className="ml-auto flex flex-wrap items-center gap-2">
            {p.chords.length > 1 && (
              <>
                <label htmlFor="capo" className="sr-only">
                  Capo
                </label>
                <select id="capo" value={capo} disabled={!showChords} onChange={(e) => change({ capo: Number(e.target.value) })} className={`${control} disabled:opacity-50`}>
                  {p.chords.map((_, i) => (
                    <option key={i} value={i}>
                      {i === 0 ? "No capo" : `Capo ${i}`}
                    </option>
                  ))}
                </select>
              </>
            )}
            {p.chords.length > 0 && (
              <button type="button" aria-pressed={view.chords} onClick={() => change({ chords: !view.chords })} className={`${control} ${view.chords ? on : ""}`}>
                Chords
              </button>
            )}
            <button type="button" aria-label="Smaller text" onClick={() => change({ size: Math.max(12, view.size - 2) })} className={control}>
              A&minus;
            </button>
            <button type="button" aria-label="Bigger text" onClick={() => change({ size: Math.min(48, view.size + 2) })} className={control}>
              A+
            </button>
            <button type="button" aria-pressed={dark} onClick={() => change({ dark: !dark })} className={`${control} ${dark ? on : ""}`}>
              Dark
            </button>
          </div>
        </div>
      </div>

      <main className="mx-auto w-full max-w-4xl flex-1 px-5 pt-5 pb-[40vh]">
        {html ? (
          <div
            className={`chart ${dark ? "dark" : ""}`}
            style={{ "--chart-size": `${view.size}px` } as React.CSSProperties}
            // Cleaned on the server to the renderer's own tags and classes (src/lib/chart.ts); notes are escaped.
            dangerouslySetInnerHTML={{ __html: html }}
          />
        ) : p.pdfURL ? (
          <div>
            <h1 className="text-3xl font-extrabold tracking-tight">{p.title}</h1>
            <p className="mt-2 text-[15px]">
              <a href={p.pdfURL} target="_blank" rel="noopener" className={`font-bold text-[#D9480F] underline ${focusRing}`}>
                Open the PDF
              </a>{" "}
              if it doesn&rsquo;t show below.
            </p>
            <iframe src={p.pdfURL} title={`${p.title} (PDF)`} className="mt-4 h-[85vh] w-full rounded-lg border border-[#13203B]/10 bg-white" />
          </div>
        ) : (
          <div>
            <h1 className="text-3xl font-extrabold tracking-tight">{p.title}</h1>
            <p className="mt-3 max-w-xl text-lg">
              {p.pdfMissing
                ? "This song's PDF hasn't reached the website yet. Ask your leader to send the set again."
                : "This song came without a chart. Ask your leader to send the set again from the latest version of the app."}
            </p>
          </div>
        )}

        <nav aria-label="Songs in this set" className="mt-16 flex justify-between gap-4 text-[17px] font-bold">
          {p.prev ? (
            <Link href={p.prev} className={`text-[#D9480F] hover:underline ${focusRing}`}>
              &larr; Previous song
            </Link>
          ) : (
            <span />
          )}
          {p.next && (
            <Link href={p.next} className={`text-[#D9480F] hover:underline ${focusRing}`}>
              Next song &rarr;
            </Link>
          )}
        </nav>
      </main>
      {p.tracks && p.tracks.length > 0 && <PracticePlayer key={p.songID} tracks={p.tracks} dark={dark} />}
    </div>
  );
}
