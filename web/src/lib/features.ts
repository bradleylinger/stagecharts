import { brand } from "@/lib/brand";

// The full feature list for /features. Every claim here is checked against the
// app's Help (App/Resources/Help.md). Keep it in step when features change.

export type Role = "lead" | "band" | "booth";

export const roles: { id: Role | "all"; label: string }[] = [
  { id: "all", label: "Everything" },
  { id: "lead", label: "I lead worship" },
  { id: "band", label: "I play in the band" },
  { id: "booth", label: "I run the booth" },
];

export type Feature = {
  name: string;
  what: string;
  for: Role[];
  /** Set only when a feature isn't on every device. */
  only?: string;
  /** Uses the person's own AI API key. */
  ai?: boolean;
};

export type FeatureGroup = { id: string; title: string; intro: string; features: Feature[] };

const all: Role[] = ["lead", "band", "booth"];
const stage: Role[] = ["lead", "band"];

export const featureGroups: FeatureGroup[] = [
  {
    id: "charts",
    title: "Charts on the stand",
    intro: "Chord charts you can read from a mic stand, in your key and your shapes.",
    features: [
      { name: "Transpose to any key", what: "Pick a key from the menu, or press [ and ] on a keyboard. The original key is always marked.", for: stage },
      { name: "Capo shapes, the band’s key", what: "Put a capo on and the chords change to the shapes you play. The key shown stays the one the band hears.", for: stage },
      { name: "A key for one set only", what: "Give a song its own key and capo for one service without changing it anywhere else.", for: ["lead"] },
      { name: "Why this key?", what: `See where a song’s key came from: the chart, your library, the set or Planning Center, and who changed it. ${brand.name} never changes a key by itself.`, for: stage },
      { name: "Text, columns and themes", what: "Each song remembers its text size. One or two columns, and Classic, Dark or Sunlight for bright stages.", for: stage },
      { name: "Tap a chord to see it", what: "Guitar chord boxes, with other shapes up the neck, or a piano keyboard with the notes named.", for: stage },
      { name: "Other guitar tunings", what: "Drop D, DADGAD, open tunings and more for chord boxes, for you or for one song.", for: ["band"] },
      { name: "Sticky notes", what: "In four colours, on a section or dragged anywhere. They travel with the set when you send it to the band.", for: stage },
      { name: "Draw with Apple Pencil", what: "Markings stick to the words, so they stay put when the key, text size or columns change. For every set, or this set only.", for: stage, only: "iPad and iPhone" },
      { name: "PDF charts work too", what: "Turn pages, autoscroll, add notes and set a capo badge on songs you only have as a PDF.", for: stage },
    ],
  },
  {
    id: "sets",
    title: "Sets and services",
    intro: "Build the service once, then let it run.",
    features: [
      { name: "Set lists with service dates", what: "Upcoming, undated and past sets, each with its total running time.", for: ["lead"] },
      { name: "Moments between songs", what: "Welcome, prayer, communion: each gets its own page with notes and what comes next.", for: ["lead", "booth"] },
      { name: "The next-song bar", what: "The next song’s title, key, capo, tempo and opening chords, always at the bottom. Swipe, tap or press a pedal to move on.", for: stage },
      { name: "Transitions into the next song", what: "Three ideas for getting from one song to the next, written from both songs’ keys, tempos and chords.", for: ["lead"], ai: true },
      { name: "A set from an email", what: "Paste the email with this week’s songs. The songs, keys and date are matched to your library for you to check.", for: ["lead"], ai: true },
      { name: "Find any song mid-set", what: "Jump to a song nobody planned. The next song then carries on with the set.", for: stage },
      { name: "Send the set to the band", what: "By Messages, Mail or AirDrop, with charts, notes, keys, tempos and practice tracks. Send it again to update their copy.", for: ["lead"] },
      { name: "Print or share as PDF", what: "One song, or the whole set with a running-order page, in the keys and capo shapes you chose.", for: stage },
      { name: "CCLI usage report", what: "Every song from your dated sets, counted and exported as a spreadsheet for your CCLI report.", for: ["lead"] },
      { name: "When was it last played?", what: "Each song shows when it was last played and how often, from your dated sets.", for: ["lead"] },
    ],
  },
  {
    id: "songs-in",
    title: "Getting songs in",
    intro: "From Planning Center, SongSelect, another app or a photo of a paper chart.",
    features: [
      { name: "Planning Center plans", what: "Import a plan as a set list, with its songs, order, keys and date.", for: ["lead"] },
      { name: "Planning Center, both ways", what: "Upcoming sets pick up changes from the plan, and key and order changes you make go back to it.", for: ["lead"] },
      { name: "Missing charts come with the plan", what: "Songs you don’t have yet come in from the arrangement’s chord chart, or its PDF.", for: ["lead"] },
      { name: "SongSelect charts that transpose", what: "Download from CCLI SongSelect and the chord sheet comes straight in, ready to play in any key.", for: ["lead"] },
      { name: "Upgrades keep everything", what: "A better version of a song replaces the old one in place. Set lists, keys, capos, notes and MIDI stay.", for: ["lead"] },
      { name: "Upgrade a pile of PDFs at once", what: "Work through every PDF-only song with a CCLI number, one SongSelect download at a time.", for: ["lead"] },
      { name: "Convert any chart", what: "A photo, scan or PDF becomes a chart you can transpose, usually in under two minutes. The original is kept.", for: ["lead"], ai: true },
      { name: "Add from any app", what: `Share a PDF, Word or Pages file, photo or chart text from Files, Mail, Safari or Notes with “Add to ${brand.name}”.`, for: stage, only: "iPad and iPhone" },
      { name: "Move from OnSong", what: "Songs, keys, capos, notes and set lists come across from an OnSong backup. OnSong isn’t changed.", for: stage },
      { name: "Search the words", what: "Find songs by title, author, CCLI number, keywords or a line of the lyrics, even inside PDFs.", for: stage },
    ],
  },
  {
    id: "pedals",
    title: "Pedals and hands-free",
    intro: "Keep your hands on your instrument.",
    features: [
      { name: "Page-turner pedals", what: "AirTurn, PageFlip, Donner, Coda and others work straight away. Choose what each key does.", for: stage },
      { name: "A pedal tester", what: "Press your pedal and see what it sent, then give it a job right there.", for: stage },
      { name: "No double page turns", what: "Ignore a second press within a quarter, half or whole second, for a bumped stand or a bouncy switch.", for: stage },
      { name: "Page down into the next song", what: "At the end of a chart, the same pedal opens the next song.", for: stage },
      { name: "Autoscroll timed to the song", what: "The chart scrolls over the song’s length, or with its backing track. Faster and slower are one tap.", for: stage },
      { name: "Bluetooth pedals that reconnect", what: "If a pedal drops out mid-set you’ll see it, and it connects again by itself when it’s back.", for: stage, only: "iPad and iPhone" },
      { name: "MIDI Learn", what: "Map any pedal, controller or DAW: press Learn, then press the button. Two controls per action.", for: ["lead"] },
      { name: "Expression pedals and knobs", what: "Scroll the chart or jump to a section with a continuous control.", for: ["lead"] },
    ],
  },
  {
    id: "click",
    title: "Click, pad and tracks",
    intro: "Everything the band plays along to, started with the song.",
    features: [
      { name: "Click and count-in", what: "Beep, woodblock or stick, counting in one to four bars or playing through. It can start when the song opens.", for: ["lead"] },
      { name: "Tap tempo", what: "Tap the song’s tempo in, on screen or from a pedal.", for: ["lead"] },
      { name: "A pad in the song’s key", what: "Warm, bright or shimmer. It crossfades to the next song’s key, or waits for your switch.", for: ["lead"] },
      { name: "Your own pad recordings", what: "Add one file per key, or just one file, and it’s shifted to every key.", for: ["lead"] },
      { name: "Backing tracks", what: "Up to 15 minutes per song, with the click lined up to the track’s first beat.", for: ["lead"] },
      { name: "Click in your ears only", what: "Click on one side and tracks on the other, or separate outputs on an audio interface.", for: ["lead"] },
      { name: "Each song its own sound", what: "Start or stop the click and pad per song, and choose its pad sound. Every device sharing the library follows.", for: ["lead"] },
      { name: "Keeps going with the screen locked", what: "The click, pad and tracks play, and MIDI keeps arriving, with another app in front.", for: ["lead"], only: "iPad and iPhone" },
    ],
  },
  {
    id: "band",
    title: "The band",
    intro: "Free for everyone who follows a leader.",
    features: [
      { name: "Follow the leader", what: "Song changes, page turns and scrolling arrive by themselves, over Wi-Fi or nearby.", for: ["band", "lead"] },
      { name: "Your settings stay yours", what: "The key comes from the leader’s set. Your capo, text size, columns and theme are your own.", for: ["band"] },
      { name: "Follow in a web browser", what: "On Android, Windows or any phone: scan the leader’s code. Nothing to install, and nothing to change by accident.", for: ["band"] },
      { name: "Older iPads welcome", what: "iPads that can’t run the latest iPadOS get a simpler viewer made for following.", for: ["band"] },
      { name: "See who’s connected", what: "The leader sees every follower. A follower is told if the leader goes quiet.", for: ["band", "lead"] },
      { name: "Practice tracks", what: "Slow a recording down without changing its pitch, play it in your key, and mute or solo each part.", for: ["band", "lead"] },
      { name: "Split a recording into parts", what: "Vocals, drums, bass and the rest, split on your own device. Then record your part over it.", for: ["band", "lead"], only: "Apple silicon Macs and recent iPads and iPhones" },
    ],
  },
  {
    id: "midi",
    title: "MIDI and routing",
    intro: "The part no other chart app does: any button, any device, any cue.",
    features: [
      { name: "USB, Bluetooth and network MIDI", what: "Everything that’s connected is listened to, with the status on one page.", for: ["lead", "booth"] },
      { name: "Routes between devices", what: "Pass MIDI from one device to another, such as a Bluetooth pedal into a network session.", for: ["lead", "booth"] },
      { name: "MIDI monitor", what: `Every message that arrives, and what ${brand.name} did with it.`, for: ["lead", "booth"] },
      { name: "When a song opens", what: "Send Program Changes, CCs and switcher commands. Flick past songs and nothing is sent until you stop.", for: ["lead", "booth"] },
      { name: "When the chart reaches a section", what: "Run a cue when the chorus comes round, from a pedal, the keyboard or a Playback cue.", for: ["lead", "booth"] },
      { name: "Open songs from MIDI", what: "By position in the set, so your controller or DAW never needs remapping week to week. Or give a song its own message.", for: ["lead"] },
      { name: "Ableton Link and MIDI clock", what: "Share the song’s tempo with Ableton Live and other apps, or send, receive or pass through clock.", for: ["lead"] },
      { name: "Playback follows your set", what: "Each song cues its place in Playback. Copy the set across, or sync it straight to Playback on the Mac.", for: ["lead"] },
      { name: "Helix and Helix Stadium", what: "A snapshot for each song, guitar EQ for the guitar you’re playing, and a preset designed for the set.", for: ["lead"], ai: true },
      { name: "Morningstar switch names", what: "Switches named after the effects each song uses.", for: ["lead"] },
      { name: "Any MIDI gear", what: "Describe a device from its manual, or let AI read the manual and draft it. Check each message before Sunday.", for: ["lead", "booth"] },
      { name: "A rig that travels", what: "Devices and rules live in your library, so every device that shares it has them. Start from a template if you like.", for: ["lead", "booth"] },
    ],
  },
  {
    id: "booth",
    title: "The booth",
    intro: "The mix, the screens and the cameras, in the same app as the band.",
    features: [
      { name: "The mix assistant", what: "Listens to every channel over the console’s USB audio and keeps the mix balanced through the service.", for: ["booth"] },
      { name: "Knows who’s leading", what: "Lifts the lead vocal for each song from the set, and brings the music down under speaking.", for: ["booth", "lead"] },
      { name: "Stays in its lane", what: "Moves faders slowly, only within the range you set. Never touches mutes or gain, and backs off when someone moves a fader.", for: ["booth"] },
      { name: "A steady stream and a quiet room", what: "Holds the stream at a steady loudness, and can keep the room under a limit.", for: ["booth"] },
      { name: "Mixer control", what: "Behringer X32 and X Air, Midas M32: faders, mutes, gain and in-ear sends from an iPad, iPhone or Mac.", for: ["booth", "lead"] },
      { name: "ATEM video switchers", what: "Program and preview, cut, auto, keys and macros, with cameras put on preview on cue with the song.", for: ["booth"] },
      { name: "A T-bar on a pedal", what: "Map switcher and mixer controls to MIDI, including a transition on an expression pedal.", for: ["booth"] },
      { name: "ProPresenter 6, 7 and 17+", what: "See what’s on screen, and step through slides from the app or a pedal.", for: ["booth", "lead"] },
      { name: "ProPresenter follows the band", what: "Or leads it. With no lyrics operator, each section the band moves to goes on screen.", for: ["booth", "lead"] },
      { name: "Lyrics without ProPresenter", what: "Big words for the room on a TV or projector, by cable or AirPlay, following the section being sung.", for: ["booth", "lead"] },
      { name: "Teleprompter and floor monitor", what: "The whole chart, scrolling with the leader’s, mirrored for teleprompter glass if needed.", for: ["booth", "lead"] },
      { name: "A device just for production", what: "Set a device up for front of house and it shows only the mixer, switchers and the stage.", for: ["booth"] },
    ],
  },
  {
    id: "library",
    title: "Your library, kept safe",
    intro: "Nothing lost the night before a service.",
    features: [
      { name: "Sync between devices", what: "With Google Drive, or a shared iCloud Drive or Dropbox folder.", for: all },
      { name: "Automatic backups", what: "Every day, and before anything big. Restore one in a tap, and undo the restore if you need to.", for: all },
      { name: "Song history", what: "See each earlier version of a song and what changed, and put one back.", for: ["lead"] },
      { name: "Is it safe to update?", what: `Check whether a new iPadOS or macOS has been tried with ${brand.name} before you install it.`, for: all },
      { name: "Feedback in the app", what: "Report a problem or ask for a feature, and read the replies, without leaving the app.", for: all },
    ],
  },
  {
    id: "ai",
    title: "AI, when you want it",
    intro: "Optional, with your own AI key. Only the songs involved are sent.",
    features: [
      { name: "Works with AI assistant apps", what: "Plan a set in good keys, find songs you haven’t played lately, or check your rig’s rules for clashes.", for: ["lead"], only: "the Mac" },
      { name: "Live control, if you allow it", what: "Off, read only, or full control of the stage and the booth. Off unless you turn it on.", for: ["lead", "booth"], only: "the Mac" },
      { name: "Backed up first", what: "Every change an assistant makes backs up your library first, and key changes say where they came from.", for: ["lead"] },
    ],
  },
];

export const featureCount = featureGroups.reduce((n, g) => n + g.features.length, 0);
