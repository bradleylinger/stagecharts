"use client";

import { useEffect, useRef, useState, useSyncExternalStore } from "react";

export type PlayerTrack = {
  sha256: string;
  label: string;
  kind: "recording" | "part";
  /** A signed storage address (good for hours), and the site's own address to fall back on when it runs out. */
  src: string;
  fallback: string;
  /** Semitones the track needs to move to be in the set's key; 0 when it already is. */
  keyShift: number;
};

const speeds = [0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 1];
const focusRing = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#D9480F]";

// Phones and tablets on iOS ignore a page's volume settings: there, only mute and solo show.
let volumeWorks: boolean | null = null;
function canSetVolume() {
  if (volumeWorks === null) {
    const a = document.createElement("audio");
    a.volume = 0.5;
    volumeWorks = a.volume === 0.5;
  }
  return volumeWorks;
}
const noChange = () => () => {};

function clock(s: number) {
  if (!Number.isFinite(s) || s < 0) return "0:00";
  const m = Math.floor(s / 60);
  return `${m}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
}

function shiftNote(n: number) {
  const steps = Math.abs(n);
  const what = steps === 1 ? "half step" : "half steps";
  return n > 0 ? `${steps} ${what} below the set` : `${steps} ${what} above the set`;
}

/**
 * The song's practice tracks: the recording and any parts, played together and kept in time. Each part can be
 * muted, soloed or turned down; everything can slow down without changing pitch. Docked at the bottom of the chart.
 */
export function PracticePlayer({ tracks, dark }: { tracks: PlayerTrack[]; dark: boolean }) {
  const audio = useRef<(HTMLAudioElement | null)[]>([]);
  const [playing, setPlaying] = useState(false);
  const [time, setTime] = useState(0);
  const [length, setLength] = useState(0);
  const [speed, setSpeed] = useState(1);
  const [open, setOpen] = useState(false);
  const [muted, setMuted] = useState<boolean[]>(() => tracks.map(() => false));
  const [solo, setSolo] = useState<number | null>(null);
  const [volume, setVolume] = useState<number[]>(() => tracks.map(() => 1));
  const canVolume = useSyncExternalStore(noChange, canSetVolume, () => true);
  const [failed, setFailed] = useState(false);
  /** A section to repeat: set its start, then its end, while listening. */
  const [loop, setLoop] = useState<{ from: number; to: number | null } | null>(null);

  /** Some phone browsers play one audio track at a time; then the person picks which. */
  const [single, setSingle] = useState<number | null>(null);

  /** The tracks that can play, in order; the first leads and the others follow it. */
  const playable = () =>
    (single === null ? audio.current : [audio.current[single]]).filter((a): a is HTMLAudioElement => Boolean(a && !a.error));
  const leader = () => playable()[0] ?? null;

  // Mute, solo and volume.
  useEffect(() => {
    audio.current.forEach((a, i) => {
      if (!a) return;
      a.muted = single !== null ? false : solo !== null ? solo !== i : muted[i];
      if (canVolume) a.volume = single !== null ? 1 : volume[i];
    });
  }, [muted, solo, volume, canVolume, single]);

  // The tracks' length. Audio can load before the page's scripts start, so read what's already there too.
  useEffect(() => {
    const known = audio.current.map((a) => (a && Number.isFinite(a.duration) ? a.duration : 0));
    if (Math.max(0, ...known) > 0) setLength((l) => Math.max(l, ...known));
  }, []);

  /** Read the length now: the event's element is gone by the time a state update runs. */
  function grow(seconds: number) {
    if (Number.isFinite(seconds) && seconds > 0) setLength((l) => Math.max(l, seconds));
  }

  // Slowing down keeps the pitch.
  useEffect(() => {
    audio.current.forEach((a) => {
      if (!a) return;
      a.preservesPitch = true;
      a.playbackRate = speed;
    });
  }, [speed]);

  // Keep the parts with the first track: a part drifting more than 80 ms is moved back in line.
  function follow() {
    const lead = leader();
    if (!lead) return;
    setTime(lead.currentTime);
    if (loop?.to != null && lead.currentTime >= loop.to) {
      seek(loop.from);
      return;
    }
    if (!lead.paused)
      for (const a of playable().slice(1)) if (Math.abs(a.currentTime - lead.currentTime) > 0.08) a.currentTime = lead.currentTime;
  }

  async function play() {
    const lead = leader();
    if (!lead) return;
    const at = lead.currentTime;
    const all = playable();
    for (const a of all) a.currentTime = at;
    try {
      await Promise.all(all.map((a) => a.play()));
      setPlaying(true);
      // A browser that plays one track at a time pauses the others straight away: switch to one track, the leader's.
      if (all.length > 1)
        setTimeout(() => {
          if (!all[0].paused && all.slice(1).some((a) => a.paused)) {
            for (const a of all.slice(1)) a.pause();
            setSingle(audio.current.indexOf(all[0]));
            setOpen(true);
          }
        }, 700);
    } catch {
      for (const a of all) a.pause();
      setPlaying(false);
    }
  }

  function pause() {
    for (const a of audio.current) a?.pause();
    setPlaying(false);
  }

  /** In one-track-at-a-time mode: switch to another track at the same point. */
  function choose(i: number) {
    const at = leader()?.currentTime ?? 0;
    const was = playing;
    pause();
    setSingle(i);
    const a = audio.current[i];
    if (!a) return;
    a.currentTime = at;
    if (was) a.play().then(() => setPlaying(true), () => setPlaying(false));
  }

  function seek(to: number) {
    for (const a of playable()) a.currentTime = to;
    setTime(to);
  }

  // Space plays and pauses, unless someone's typing.
  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key !== " " || (e.target as HTMLElement).closest("input, select, textarea, button, a")) return;
      e.preventDefault();
      if (playing) pause();
      else play();
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  // Stop when leaving the song.
  useEffect(() => () => audio.current.forEach((a) => a?.pause()), []);

  // A signed address that ran out (the page sat open for hours) falls back to the site, which signs a new one.
  function onError(i: number) {
    const a = audio.current[i];
    if (!a) return;
    if (a.src !== new URL(tracks[i].fallback, location.href).href) {
      const at = leader()?.currentTime ?? 0;
      a.src = tracks[i].fallback;
      a.currentTime = at;
      return;
    }
    if (audio.current.every((x) => !x || x.error)) setFailed(true);
  }

  const panel = dark ? "bg-[#1c1c1e] border-white/15 text-[#f2f2f2]" : "bg-white border-[#13203B]/15 text-[#13203B]";
  const control = `rounded-lg border px-3 py-1.5 text-[15px] font-bold ${focusRing} ${
    dark ? "border-white/25 bg-[#2c2c2e] text-[#f2f2f2]" : "border-[#13203B]/20 bg-white text-[#13203B]"
  }`;
  const on = "!border-[#D9480F] !bg-[#D9480F] !text-white";
  const parts = tracks.length > 1;

  return (
    <section aria-label="Practice tracks" className={`fixed inset-x-0 bottom-0 z-20 border-t shadow-[0_-4px_16px_rgba(19,32,59,0.08)] ${panel}`}>
      {tracks.map((t, i) => (
        <audio
          key={t.sha256}
          ref={(el) => {
            audio.current[i] = el;
          }}
          src={t.src}
          preload="metadata"
          onLoadedMetadata={(e) => grow(e.currentTarget.duration)}
          onDurationChange={(e) => grow(e.currentTarget.duration)}
          onTimeUpdate={(e) => e.currentTarget === leader() && follow()}
          onEnded={(e) => e.currentTarget === leader() && pause()}
          onError={() => onError(i)}
        />
      ))}

      {open && parts && (
        <ul className="mx-auto max-h-[40vh] w-full max-w-4xl overflow-y-auto px-4 pt-3">
          {tracks.map((t, i) => {
            const silent = single !== null ? single !== i : solo !== null ? solo !== i : muted[i];
            return (
              <li key={t.sha256} className="flex flex-wrap items-center gap-x-3 gap-y-1 py-1.5">
                <span className={`min-w-0 flex-1 ${silent ? "opacity-50" : ""}`}>
                  <span className="block truncate text-[16px] font-bold">{t.label}</span>
                  {t.keyShift !== 0 && <span className="block text-[13px] opacity-75">{shiftNote(t.keyShift)}</span>}
                </span>
                {single !== null ? (
                  <button type="button" aria-pressed={single === i} onClick={() => choose(i)} className={`${control} ${single === i ? on : ""}`}>
                    {single === i ? "Playing" : "Play this"}
                    <span className="sr-only"> {t.label}</span>
                  </button>
                ) : (
                  <>
                    <button type="button" aria-pressed={muted[i]} onClick={() => setMuted((m) => m.map((x, j) => (j === i ? !x : x)))} className={`${control} ${muted[i] ? on : ""}`}>
                      Mute<span className="sr-only"> {t.label}</span>
                    </button>
                    <button type="button" aria-pressed={solo === i} onClick={() => setSolo((s) => (s === i ? null : i))} className={`${control} ${solo === i ? on : ""}`}>
                      Solo<span className="sr-only"> {t.label}</span>
                    </button>
                  </>
                )}
                {canVolume && single === null && (
                  <input
                    type="range"
                    min={0}
                    max={1}
                    step={0.05}
                    value={volume[i]}
                    aria-label={`${t.label} volume`}
                    onChange={(e) => setVolume((v) => v.map((x, j) => (j === i ? Number(e.target.value) : x)))}
                    className="w-28 accent-[#D9480F]"
                  />
                )}
              </li>
            );
          })}
          {single !== null && (
            <li className="pt-1 text-[14px]">This browser plays one track at a time. Choose the one to hear; the app plays them together.</li>
          )}
          <li className="pt-1 pb-2 text-[13px] opacity-70">Practice tracks are for your team&rsquo;s rehearsal only.</li>
        </ul>
      )}

      <div className="mx-auto flex w-full max-w-4xl flex-wrap items-center gap-x-3 gap-y-2 px-4 py-2.5">
        <button
          type="button"
          onClick={() => (playing ? pause() : play())}
          disabled={failed}
          aria-label={playing ? "Pause" : "Play"}
          className={`flex h-11 w-11 shrink-0 items-center justify-center rounded-full bg-[#D9480F] text-white disabled:opacity-40 ${focusRing}`}
        >
          {playing ? (
            <svg viewBox="0 0 20 20" className="h-5 w-5" aria-hidden="true">
              <rect x="4" y="3" width="4.5" height="14" rx="1" fill="currentColor" />
              <rect x="11.5" y="3" width="4.5" height="14" rx="1" fill="currentColor" />
            </svg>
          ) : (
            <svg viewBox="0 0 20 20" className="ml-0.5 h-5 w-5" aria-hidden="true">
              <path d="M5 3.5v13a1 1 0 0 0 1.5.86l11-6.5a1 1 0 0 0 0-1.72l-11-6.5A1 1 0 0 0 5 3.5Z" fill="currentColor" />
            </svg>
          )}
        </button>
        <div className="flex min-w-[10rem] flex-1 items-center gap-2 text-[13px] tabular-nums">
          <span>{clock(time)}</span>
          <input
            type="range"
            min={0}
            max={length || 0}
            step={0.1}
            value={Math.min(time, length || 0)}
            onChange={(e) => seek(Number(e.target.value))}
            aria-label="Position in the song"
            aria-valuetext={`${clock(time)} of ${clock(length)}`}
            className="min-w-0 flex-1 accent-[#D9480F]"
          />
          <span>{clock(length)}</span>
        </div>
        <label htmlFor="speed" className="sr-only">
          Speed
        </label>
        <select id="speed" value={speed} onChange={(e) => setSpeed(Number(e.target.value))} className={control}>
          {speeds.map((s) => (
            <option key={s} value={s}>
              {s === 1 ? "Full speed" : `${Math.round(s * 100)}%`}
            </option>
          ))}
        </select>
        <button
          type="button"
          onClick={() => {
            const now = leader()?.currentTime ?? 0;
            if (!loop) setLoop({ from: now, to: null });
            else if (loop.to === null && now > loop.from + 0.5) {
              setLoop({ ...loop, to: now });
              seek(loop.from);
            } else setLoop(null);
          }}
          aria-pressed={Boolean(loop?.to != null)}
          className={`${control} ${loop ? on : ""}`}
        >
          {!loop ? "Loop from here" : loop.to === null ? `Loop to here (from ${clock(loop.from)})` : `Looping ${clock(loop.from)}–${clock(loop.to)}`}
          {loop?.to != null && <span className="sr-only">. Press to stop looping.</span>}
        </button>
        {parts && (
          <button type="button" aria-expanded={open} onClick={() => setOpen((o) => !o)} className={`${control} ${open ? on : ""}`}>
            Parts ({tracks.length})
          </button>
        )}
        {failed && <p className="w-full text-[14px]">These tracks won&rsquo;t play. Reload the page, or ask your leader to send the set again.</p>}
        {!parts && tracks[0].keyShift !== 0 && <p className="w-full text-[13px] opacity-75">The recording is {shiftNote(tracks[0].keyShift)}.</p>}
      </div>
    </section>
  );
}
