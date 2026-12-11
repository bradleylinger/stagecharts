// A small chord transposer for the site's demo charts. The app's full engine (ChordProKit) gets a TypeScript
// port later; this covers the chord symbols the demo songs use.

const SHARPS = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
const FLATS = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"];
const FLAT_KEYS = new Set(["F", "Bb", "Eb", "Ab", "Db", "Gb", "Dm", "Gm", "Cm", "Fm", "Bbm", "Ebm"]);

export const KEYS = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"];

function noteIndex(note: string): number {
  const i = SHARPS.indexOf(note);
  return i >= 0 ? i : FLATS.indexOf(note);
}

function spell(index: number, key: string): string {
  const n = ((index % 12) + 12) % 12;
  return (FLAT_KEYS.has(key) ? FLATS : SHARPS)[n];
}

/** Semitones from one key to another, in the range -5…6 so capo math stays small. */
export function interval(from: string, to: string): number {
  let d = noteIndex(to.replace(/m$/, "")) - noteIndex(from.replace(/m$/, ""));
  d = ((d % 12) + 12) % 12;
  return d > 6 ? d - 12 : d;
}

/** Transposes one chord symbol, including slash chords: "G/B" up 2 in D → "A/C#". */
export function transposeChord(chord: string, semitones: number, targetKey: string): string {
  return chord.replace(/([A-G][#b]?)/g, (root) => {
    const i = noteIndex(root);
    return i < 0 ? root : spell(i + semitones, targetKey);
  });
}

export function transposeKey(key: string, semitones: number): string {
  const minor = key.endsWith("m");
  const root = spell(noteIndex(key.replace(/m$/, "")) + semitones, "C");
  const pretty = { "C#": "Db", "D#": "Eb", "G#": "Ab", "A#": "Bb" }[root] ?? root;
  return minor ? `${pretty}m` : pretty;
}

export type Segment = { chord?: string; text: string };

/** Splits a ChordPro line, "[G]Amazing [G7]grace", into chord-over-lyric segments. */
export function parseLine(line: string): Segment[] {
  const out: Segment[] = [];
  const re = /\[([^\]]+)\]/g;
  let last = 0;
  let pending: string | undefined;
  let m: RegExpExecArray | null;
  while ((m = re.exec(line))) {
    if (m.index > last || pending) out.push({ chord: pending, text: line.slice(last, m.index) });
    pending = m[1];
    last = re.lastIndex;
  }
  out.push({ chord: pending, text: line.slice(last) });
  return out.filter((s) => s.chord || s.text);
}
