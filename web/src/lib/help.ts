import raw from "@/generated/help.json";
import { brand } from "@/lib/brand";

// The app's Help, as made by scripts/help.mjs from App/Resources/Help.md.
// Help.md written before the app was renamed says StageCharts; the site always shows the current name, and builds
// every address from the renamed title, so addresses stay the same either way.

type RawItem = { text: string; children?: string[] };
type RawBlock = { type: "p"; text: string } | { type: "ul" | "ol"; items: RawItem[] };
type RawArticle = { slug: string; title: string; keywords: string[]; blocks: RawBlock[] };

export type HelpBlock = RawBlock;
export type HelpArticle = { id: string; slug: string; title: string; keywords: string[]; blocks: HelpBlock[]; summary: string; group: string };
export type HelpGroup = { id: string; title: string; articles: HelpArticle[] };

const rename = (s: string) => s.replaceAll("StageCharts", brand.name);
export const slugify = (s: string) =>
  s.toLowerCase().replace(/[’']/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
export const plain = (s: string) => s.replaceAll("**", "");

// Groups by the article's address on the site (from its title, with the current name). New articles land in "More".
const groupOrder: { id: string; title: string; ids: string[] }[] = [
  { id: "start", title: "Getting started", ids: ["find-your-way-around-the-app", "choose-what-this-device-is-for", "search-for-a-song", "search-with-several-words", "is-it-safe-to-update-ipados-or-macos", "sign-in-to-a-cues-account"] },
  { id: "charts", title: "Charts", ids: ["transpose-a-song-or-set-its-capo", "use-a-different-key-for-a-song-in-one-set", "find-out-why-a-song-is-in-the-wrong-key", "change-text-size-columns-and-colours", "read-the-chart-in-bright-sunlight-or-from-further-away", "see-how-to-play-a-chord", "use-another-guitar-tuning-for-chord-boxes", "add-a-sticky-note-to-a-chart", "draw-on-a-chart-with-apple-pencil", "use-pdf-only-songs", "make-a-pdf-only-song-transposable", "print-a-chart-or-set-list"] },
  { id: "sets", title: "Sets and services", ids: ["make-a-set-list", "add-reorder-and-remove-songs-in-a-set", "add-a-moment-between-songs", "set-a-songs-tempo-and-time-signature", "play-a-set-on-stage", "go-to-the-next-song", "find-any-song-in-the-middle-of-a-set", "choose-a-transition-into-the-next-song", "build-a-set-list-from-an-email", "send-a-set-list-to-your-band", "send-a-set-to-your-bands-web-page", "copy-a-set-list", "see-how-long-a-set-is", "see-when-a-song-was-played", "make-a-ccli-usage-report"] },
  { id: "songs", title: "Getting songs in", ids: ["import-songs", "connect-planning-center", "import-a-plan-from-planning-center", "get-songs-from-songselect", "move-your-library-from-onsong", "add-a-chart-from-another-app-share-add-to-cues", "convert-a-chart-with-ai", "bring-in-charts-from-word-pages-or-ultimate-guitar"] },
  { id: "pedals", title: "Pedals and scrolling", ids: ["turn-pages-with-a-foot-pedal", "test-a-pedal-and-choose-what-its-keys-do", "stop-one-pedal-press-turning-two-pages", "go-to-the-next-song-at-the-end-of-a-chart", "reconnect-a-bluetooth-midi-pedal", "scroll-a-chart-automatically", "set-how-long-autoscroll-takes"] },
  { id: "click", title: "Click, pad and tracks", ids: ["start-a-click-or-count-in", "play-a-pad-in-the-songs-key", "use-your-own-pad-recordings", "give-a-song-its-own-click-and-pad", "add-a-backing-track-to-a-song", "start-the-click-with-a-backing-track", "send-the-click-to-your-in-ears-only", "practise-with-a-recording-and-split-tracks"] },
  { id: "band", title: "The band", ids: ["invite-your-band-to-your-team", "lead-the-bands-devices", "fix-a-band-follower-that-isnt-getting-song-changes", "let-bandmates-follow-on-android-windows-or-any-browser", "use-the-band-viewer-on-an-older-ipad"] },
  { id: "midi", title: "MIDI and your rig", ids: ["map-a-midi-pedal-or-controller-with-learn", "open-songs-from-midi", "send-midi-when-a-song-opens", "connect-midi-over-usb-bluetooth-or-the-network", "sync-tempo-with-ableton-link-or-midi-clock", "make-playback-follow-your-set", "make-helix-presets-for-a-set", "add-other-midi-gear", "copy-your-rig-to-another-device"] },
  { id: "booth", title: "The booth", ids: ["control-a-behringer-or-midas-mixer", "use-the-mix-assistant", "control-an-atem-video-switcher", "connect-propresenter", "keep-propresenter-and-cues-together", "show-lyrics-on-a-tv-projector-or-floor-monitor", "use-a-teleprompter-or-stage-monitor"] },
  { id: "library", title: "Your library", ids: ["sync-your-library-with-google-drive", "keep-your-library-in-icloud-drive-or-dropbox", "restore-your-library-from-a-backup", "get-back-an-earlier-version-of-a-song"] },
  { id: "ai", title: "AI features", ids: ["set-up-the-ai-features", "use-an-ai-assistant-with-your-cues-library-mac", "let-an-ai-assistant-see-or-control-the-stage-live-control"] },
  { id: "feedback", title: "Feedback", ids: ["report-a-problem-or-ask-for-a-feature", "follow-a-report-you-sent"] },
];
const groupOf = new Map(groupOrder.flatMap((g) => g.ids.map((id) => [id, g.id] as const)));

function convert(a: RawArticle): HelpArticle {
  const title = rename(a.title);
  const blocks: HelpBlock[] = a.blocks.map((b) =>
    b.type === "p"
      ? { type: "p", text: rename(b.text) }
      : { type: b.type, items: b.items.map((i) => ({ text: rename(i.text), children: i.children?.map(rename) })) },
  );
  const first = blocks.find((b) => b.type === "p");
  const summary = plain(first && first.type === "p" ? first.text : title);
  const slug = slugify(title);
  return { id: slug, slug, title, keywords: a.keywords, blocks, summary, group: groupOf.get(slug) ?? "more" };
}

export const helpArticles: HelpArticle[] = (raw as RawArticle[]).map(convert);

export const helpGroups: HelpGroup[] = [...groupOrder, { id: "more", title: "More", ids: [] }]
  .map((g) => ({
    id: g.id,
    title: g.title,
    articles:
      g.id === "more"
        ? helpArticles.filter((a) => a.group === "more")
        : g.ids.flatMap((id) => helpArticles.filter((a) => a.id === id)),
  }))
  .filter((g) => g.articles.length > 0);

export const helpArticle = (slug: string) => helpArticles.find((a) => a.slug === slug);

/** Everything a search should match, lower-cased: title, keywords and the words of the article. */
export function searchText(a: HelpArticle) {
  const words = a.blocks.flatMap((b) => (b.type === "p" ? [b.text] : b.items.flatMap((i) => [i.text, ...(i.children ?? [])])));
  return plain([a.title, a.keywords.join(" "), ...words].join(" ")).toLowerCase();
}
