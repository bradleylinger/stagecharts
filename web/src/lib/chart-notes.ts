// Puts a song's sticky notes into its chart HTML, under each section's heading (or at the top), on the server and in
// the browser alike. The chart is already clean; note text is escaped here.

export type StickyNote = { section: number | null; text: string; tint: "yellow" | "pink" | "blue" | "green" };

const escape = (s: string) =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");

const note = (n: StickyNote) => `<div class="sticky t-${n.tint}">${escape(n.text)}</div>`;

export function withNotes(html: string, notes: StickyNote[]): string {
  if (!notes.length) return html;
  let out = html;
  const top: StickyNote[] = [];
  for (const n of notes) {
    if (n.section === null) {
      top.push(n);
      continue;
    }
    const open = new RegExp(`(<section[^>]*data-s="${n.section}"[^>]*>\\s*(?:<h2>.*?</h2>)?)`);
    if (open.test(out)) out = out.replace(open, (m) => m + note(n));
    else top.push(n);
  }
  if (!top.length) return out;
  // At the top: after the title, artist and key line, before the first section.
  const first = out.indexOf("<section");
  const block = top.map(note).join("");
  return first < 0 ? out + block : out.slice(0, first) + block + out.slice(first);
}
