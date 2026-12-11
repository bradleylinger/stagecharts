import { atkinson } from "@/fonts/fonts";
import { ChartLines } from "@/components/chart/ChartLines";
import { brand } from "@/lib/brand";
import { amazingGrace, demoSet } from "@/lib/demo-songs";
import { ChordHeadline } from "@/components/home/ChordHeadline";

const ink = "text-[#13203B]";

const notes = {
  left: [
    { title: "Your shapes, the band’s key", body: "Put a capo on and the chords change to what you play. The key the band hears stays the same." },
    { title: "A key for this Sunday only", body: "Change a song’s key in this set and it stays as it was everywhere else." },
  ],
  right: [
    { title: "Pages turn with your foot", body: "Any Bluetooth or USB pedal, or let the chart scroll at the song’s own pace." },
    { title: "The band turns with you", body: "Every bandmate’s iPad follows your song changes and page turns. Their capo and text size stay their own." },
  ],
};

const roles = [
  {
    who: "The worship leader",
    does: ["Imports the plan from Planning Center", "Picks the keys, leads from an iPad", "Starts the click, pad and tracks with one pedal"],
  },
  {
    who: "The band",
    does: ["Follows the leader on their own iPad or iPhone", "Or on any phone or laptop, in a web browser", "Sets their own capo, size and dark mode"],
  },
  {
    who: "The booth",
    does: ["Mixer scenes change with the song", "ProPresenter shows the right lyrics", "ATEM cameras and the stream follow along"],
  },
];

const worksWith = [
  ["Planning Center", "plans in, keys and order back"],
  ["CCLI SongSelect", "chord sheets that transpose"],
  ["ProPresenter", "6, 7 and the new 17+"],
  ["Behringer and Midas", "X32, M32 and X Air mixers"],
  ["Blackmagic ATEM", "Mini, Television Studio and more"],
  ["Line 6 Helix", "Helix and Helix Stadium presets"],
  ["MIDI gear", "Morningstar, pedals, Ableton Link"],
  ["OnSong", "move your whole library across"],
];

export default function DirectionB() {
  return (
    <div className={`${atkinson.variable} font-[family-name:var(--font-atkinson)] bg-[#F4F6FA] ${ink} antialiased`}>
      <nav className="mx-auto flex max-w-6xl items-center justify-between px-6 py-6" aria-label="Main">
        <a href="#" className="text-lg font-extrabold">
          {brand.name}
        </a>
        <ul className="hidden gap-8 text-[15px] text-[#4A5878] md:flex">
          <li><a href="#chart" className="hover:text-[#13203B]">How it works</a></li>
          <li><a href="#roles" className="hover:text-[#13203B]">For your team</a></li>
          <li><a href="#works-with" className="hover:text-[#13203B]">Works with</a></li>
          <li><a href="#pricing" className="hover:text-[#13203B]">Pricing</a></li>
        </ul>
        <a href={brand.testFlightURL} className="rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52]">
          Join the beta
        </a>
      </nav>

      {/* Hero: the page as a chart */}
      <header className="mx-auto max-w-6xl px-6 pt-12 pb-20 md:pt-20">
        <ChordHeadline />
        <p className="mt-10 max-w-2xl text-xl leading-relaxed text-[#33415F]">
          Chord charts and set lists for worship teams. When you move to the next song, the click, the pads, the guitar presets, the mixer, the lyrics and the cameras move with you.
        </p>
        <div className="mt-9 flex flex-wrap items-center gap-3">
          <a href={brand.testFlightURL} className="inline-flex h-13 items-center rounded-full bg-[#D9480F] px-7 text-lg font-bold text-white hover:bg-[#c23f0c] focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#D9480F]">
            Join the beta on iPad or iPhone
          </a>
          <a href={brand.macDownloadURL} className="inline-flex h-13 items-center rounded-full px-6 text-lg font-bold ring-2 ring-[#13203B]/15 hover:bg-white">
            Get it for Mac
          </a>
        </div>
        <p className="mt-4 text-[15px] text-[#6B7896]">Free during the beta.</p>
      </header>

      {/* The marked-up chart */}
      <section id="chart" className="bg-white">
        <div className="mx-auto max-w-6xl px-6 py-24">
          <h2 className="max-w-3xl text-4xl leading-tight font-extrabold tracking-tight md:text-5xl">
            The chart you already read, with everything else built in.
          </h2>
          <div className="mt-16 grid items-start gap-10 lg:grid-cols-[1fr_minmax(0,30rem)_1fr]">
            <div className="space-y-10 lg:pt-24 lg:text-right">
              {notes.left.map((n) => (
                <div key={n.title}>
                  <p className="text-lg font-bold">{n.title}</p>
                  <p className="mt-1 text-[#4A5878]">{n.body}</p>
                </div>
              ))}
            </div>

            <figure className="relative rounded-xl bg-white p-8 shadow-[0_1px_2px_rgba(19,32,59,0.08),0_24px_60px_-20px_rgba(19,32,59,0.25)] ring-1 ring-[#13203B]/10">
              <div className="flex items-start justify-between gap-4">
                <div>
                  <p className="text-2xl font-extrabold">{amazingGrace.title}</p>
                  <p className="text-[15px] text-[#6B7896]">{amazingGrace.author}</p>
                </div>
                <div className="text-right text-[15px]">
                  <p className="font-bold">Key of G</p>
                  <p className="relative inline-block font-bold text-[#D9480F]">
                    Capo 2, F shapes
                    {/* a hand-drawn pencil circle, as if marked with Apple Pencil */}
                    <svg aria-hidden viewBox="0 0 160 48" className="pointer-events-none absolute -top-2.5 -left-5 h-[calc(100%+1.25rem)] w-[calc(100%+2.5rem)]" fill="none">
                      <path d="M12 30C10 14 50 5 92 6c38 1 62 9 60 22-2 14-44 18-82 17C34 44 6 40 9 24" stroke="#D9480F" strokeWidth="2" strokeLinecap="round" />
                    </svg>
                  </p>
                </div>
              </div>
              <ChartLines
                className="mt-8"
                song={amazingGrace}
                shift={-2}
                spellKey="F"
                sectionClass="mb-1 text-[13px] font-bold text-[#6B7896]"
                chordClass="text-[15px] font-bold text-[#D9480F]"
                lyricClass="text-[18px] leading-snug"
              />
              <p className="absolute top-[56%] -right-4 w-36 rotate-3 lg:-right-24 bg-[#FFE58A] p-3 text-[15px] leading-snug shadow-md">
                Build from here. Drums in on &ldquo;precious&rdquo;.
              </p>
              <figcaption className="mt-8 flex items-center justify-between rounded-lg bg-[#13203B] px-4 py-3 text-[15px] text-white">
                <span className="text-white/60">Next</span>
                <span className="font-bold">{demoSet[2].title}</span>
                <span className="font-bold text-[#FFB38F]">{demoSet[2].key}</span>
              </figcaption>
            </figure>

            <div className="space-y-10 lg:pt-24">
              {notes.right.map((n) => (
                <div key={n.title}>
                  <p className="text-lg font-bold">{n.title}</p>
                  <p className="mt-1 text-[#4A5878]">{n.body}</p>
                </div>
              ))}
            </div>
          </div>
        </div>
      </section>

      {/* Roles */}
      <section id="roles" className="mx-auto max-w-6xl px-6 py-24">
        <h2 className="max-w-3xl text-4xl leading-tight font-extrabold tracking-tight md:text-5xl">
          From the platform to the booth.
        </h2>
        <p className="mt-4 max-w-2xl text-xl text-[#4A5878]">Each person&rsquo;s device shows what they need, and they all move together.</p>
        <div className="mt-14 grid gap-6 md:grid-cols-3">
          {roles.map((r) => (
            <div key={r.who} className="rounded-2xl bg-white p-7 ring-1 ring-[#13203B]/8">
              <h3 className="text-2xl font-extrabold">{r.who}</h3>
              <ul className="mt-5 space-y-3 text-[17px] text-[#33415F]">
                {r.does.map((d) => (
                  <li key={d} className="flex gap-3">
                    <span className="mt-2.5 h-1.5 w-1.5 shrink-0 rounded-full bg-[#D9480F]" aria-hidden />
                    {d}
                  </li>
                ))}
              </ul>
            </div>
          ))}
        </div>
      </section>

      {/* Works with */}
      <section id="works-with" className="bg-[#13203B] text-white">
        <div className="mx-auto grid max-w-6xl gap-12 px-6 py-24 lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]">
          <div>
            <h2 className="text-4xl leading-tight font-extrabold tracking-tight md:text-5xl">Plays well with your gear.</h2>
            <p className="mt-4 text-xl text-white/70">No new hardware. It connects to what your church already has.</p>
          </div>
          <dl className="grid gap-x-10 gap-y-6 sm:grid-cols-2">
            {worksWith.map(([name, what]) => (
              <div key={name} className="border-t border-white/15 pt-4">
                <dt className="text-lg font-bold">{name}</dt>
                <dd className="text-white/65">{what}</dd>
              </div>
            ))}
          </dl>
        </div>
      </section>

      {/* Pricing */}
      <section id="pricing" className="mx-auto max-w-6xl px-6 py-24 text-center">
        <h2 className="text-4xl leading-tight font-extrabold tracking-tight md:text-6xl">Free during the beta.</h2>
        <p className="mx-auto mt-5 max-w-xl text-xl text-[#4A5878]">
          Band members who follow along will always be free. After launch, leaders and production teams pay one fair price, and nobody is ever locked out before a service.
        </p>
        <a href={brand.testFlightURL} className="mt-10 inline-flex h-13 items-center rounded-full bg-[#D9480F] px-8 text-lg font-bold text-white hover:bg-[#c23f0c]">
          Join the beta
        </a>
      </section>

      <footer className="border-t border-[#13203B]/10">
        <div className="mx-auto flex max-w-6xl flex-wrap justify-between gap-4 px-6 py-8 text-[15px] text-[#6B7896]">
          <span>{brand.name}, for worship teams and the people behind them.</span>
          <span className="flex gap-6">
            <a href="#">Help</a>
            <a href="#">Privacy</a>
            <a href={`mailto:${brand.supportEmail}`}>Contact</a>
          </span>
        </div>
      </footer>
    </div>
  );
}
