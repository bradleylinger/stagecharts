import { parseLine, transposeChord } from "@/lib/chords";
import type { DemoSong as DemoSongLike } from "@/lib/demo-songs";

type Props = {
  song: DemoSongLike;
  /** Semitones to move the written chords (key change minus capo). */
  shift: number;
  /** The key the chords are spelled in, after the shift. */
  spellKey: string;
  className?: string;
  sectionClass?: string;
  chordClass?: string;
  lyricClass?: string;
  sections?: number;
};

/** Chord-over-lyric chart lines, the way the app lays a ChordPro chart out. */
export function ChartLines({ song, shift, spellKey, className, sectionClass, chordClass, lyricClass, sections }: Props) {
  return (
    <div className={className}>
      {song.sections.slice(0, sections ?? song.sections.length).map((section) => (
        <div key={section.name} className="mb-5 last:mb-0">
          <p className={sectionClass}>{section.name}</p>
          {section.lines.map((line, i) => (
            <p key={i} className="flex flex-wrap items-end">
              {parseLine(line).map((seg, j) => (
                <span key={j} className="inline-flex flex-col">
                  <span className={chordClass} aria-hidden={!seg.chord}>
                    {seg.chord ? transposeChord(seg.chord, shift, spellKey) : " "}
                    {seg.chord ? " " : ""}
                  </span>
                  <span className={lyricClass} style={{ whiteSpace: "pre" }}>
                    {seg.text || " "}
                  </span>
                </span>
              ))}
            </p>
          ))}
        </div>
      ))}
    </div>
  );
}
