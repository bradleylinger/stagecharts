import Image from "next/image";
import Link from "next/link";
import { ChartLines } from "@/components/chart/ChartLines";
import { ChordHeadline } from "@/components/home/ChordHeadline";
import { CueMap } from "@/components/home/CueMap";
import { MixDemo } from "@/components/home/MixDemo";
import { BetaSignup } from "@/components/site/BetaSignup";
import { SiteFooter, SiteNav, focus } from "@/components/site/SiteChrome";
import { brand, plans } from "@/lib/brand";
import { amazingGrace, demoSet } from "@/lib/demo-songs";

const more = `inline-block text-[17px] font-bold underline decoration-2 underline-offset-4 ${focus}`;
const h2 = "text-4xl leading-tight font-extrabold tracking-tight md:text-5xl";

const doors = [
  { href: "#leaders", who: "I lead worship", what: "Charts wired to your planning, and every cue on a pedal." },
  { href: "#band", who: "I play in the band", what: "Follow your leader’s songs and page turns. Free, always." },
  { href: "#booth", who: "I run the booth", what: "A mix assistant, plus the mixer, lyrics and cameras in one app." },
];

const leaderNotes = {
  left: [
    { title: "Sunday’s plan, already here", body: "Import the plan from Planning Center: the songs, their order and keys. Changes go back." },
    { title: "SongSelect charts that transpose", body: "Bring in chord sheets from CCLI SongSelect, then play them in any key." },
  ],
  right: [
    { title: "Your shapes, the band’s key", body: "Put a capo on and the chords change to what you play. The key the band hears stays the same." },
    { title: "Control it from anything", body: "Any Bluetooth or USB pedal, a Morningstar, a keyboard or your DAW. Press Learn, press the button, done." },
  ],
};

const rules = [
  { when: "Footswitch A", then: "Next song, on every band device" },
  { when: "A song opens", then: "Helix snapshot, guitar EQ, Morningstar switch names and the song in Playback" },
  { when: "The chart reaches the chorus", then: "ProPresenter puts the chorus on screen and the ATEM runs a camera macro" },
  { when: "Playback fires a cue", then: "The leader’s iPad opens that song" },
  { when: "Expression pedal", then: "Scrolls the chart" },
];

const bandPoints = [
  { title: "It follows your leader", body: "Song changes and page turns arrive by themselves, in the key your leader set." },
  { title: "Your chart, your way", body: "Your own capo, text size, columns and a dark stage theme. Nobody else’s settings change." },
  { title: "No iPad? No problem", body: "Scan your leader’s code and follow along in a web browser on any phone or laptop." },
];

const booth = [
  { name: "Mixers", what: "Behringer X32 and X Air, Midas M32: faders, mutes, gain and in-ear mixes from an iPad" },
  { name: "Video switchers", what: "Blackmagic ATEM: cameras on preview, cuts and macros, on cue with the song" },
  { name: "Lyrics", what: "ProPresenter 6, 7 and 17+: follows the band, or leads it when there’s no lyrics operator" },
  { name: "Stage display", what: "Lyrics or the chart on a TV, projector or floor monitor" },
];

const worksWith = [
  ["Planning Center", "plans in, keys and order back"],
  ["CCLI SongSelect", "chord sheets that transpose"],
  ["ProPresenter", "6, 7 and the new 17+"],
  ["Behringer and Midas", "X32, M32 and X Air mixers"],
  ["Blackmagic ATEM", "Mini, Television Studio and more"],
  ["Line 6 Helix", "Helix and Helix Stadium presets"],
  ["Playback and backing tracks", "the right song, cued by MIDI"],
  ["MIDI gear", "Morningstar, pedals, Ableton Link, MIDI clock"],
];

const tellLeader = `mailto:?subject=${encodeURIComponent(`Have you seen ${brand.name}?`)}&body=${encodeURIComponent(
  `It puts our charts on every stand and follows you from song to song, and it runs the click, tracks and presets too. Band members use it free.\n\n${brand.siteURL}`,
)}`;

function Dot() {
  return <span className="mt-2.5 h-1.5 w-1.5 shrink-0 rounded-full bg-[#D9480F]" aria-hidden />;
}

export default function Home() {
  return (
    <div className="bg-[#F4F6FA] text-[#13203B]">
      <SiteNav />

      <main>
        {/* Hero: an assistant, connected to everything */}
        <header className="mx-auto max-w-6xl px-6 pt-10 md:pt-16">
          <ChordHeadline picker={false} />
          <div className="mt-8 grid gap-8 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)] lg:items-end">
            <p className="max-w-2xl text-xl leading-relaxed text-[#33415F]">
              {brand.name} is a service assistant for worship teams. It puts the music on every stand, and when the song changes, it sends the cue to your gear: tracks, guitar rigs, the mixer, lyrics and cameras.
            </p>
            <div>
              <div className="flex flex-wrap items-center gap-3">
                <a href={brand.testFlightURL} className={`inline-flex h-13 items-center rounded-full bg-[#D9480F] px-7 text-lg font-bold text-white hover:bg-[#c23f0c] ${focus}`}>
                  Join the beta on iPad or iPhone
                </a>
                <a href={brand.macDownloadURL} className={`inline-flex h-13 items-center rounded-full px-6 text-lg font-bold ring-2 ring-[#13203B]/15 hover:bg-white ${focus}`}>
                  Get it for Mac
                </a>
              </div>
              <p className="mt-3 text-[15px] text-[#6B7896]">
                Free during the beta. Needs {brand.requirements.ios} or {brand.requirements.mac}.
              </p>
            </div>
          </div>
          <div className="mt-14">
            <CueMap />
          </div>
        </header>

        {/* Find your part */}
        <nav aria-label="Find your part" className="mx-auto max-w-6xl px-6 pt-16 pb-8">
          <ul className="grid gap-4 md:grid-cols-3">
            {doors.map((d) => (
              <li key={d.href}>
                <a href={d.href} className={`block h-full border-t-2 border-[#13203B] pt-4 hover:border-[#D9480F] ${focus}`}>
                  <span className="block text-2xl font-extrabold">{d.who}</span>
                  <span className="mt-1 block text-[17px] text-[#4A5878]">{d.what}</span>
                </a>
              </li>
            ))}
          </ul>
        </nav>

        {/* Leaders: the chart, wired to planning and control */}
        <section id="leaders" className="scroll-mt-4 bg-white">
          <div className="mx-auto max-w-6xl px-6 py-24">
            <h2 className={`max-w-3xl ${h2}`}>For worship leaders: the chart you already read, wired to everything else.</h2>
            <div className="mt-16 grid items-start gap-10 lg:grid-cols-[1fr_minmax(0,30rem)_1fr]">
              <div className="space-y-10 lg:pt-24 lg:text-right">
                {leaderNotes.left.map((n) => (
                  <div key={n.title}>
                    <h3 className="text-lg font-bold">{n.title}</h3>
                    <p className="mt-1 text-[#4A5878]">{n.body}</p>
                  </div>
                ))}
              </div>

              <figure className="relative rounded-xl bg-white p-6 shadow-[0_1px_2px_rgba(19,32,59,0.08),0_24px_60px_-20px_rgba(19,32,59,0.25)] ring-1 ring-[#13203B]/10 sm:p-8">
                <div className="flex items-start justify-between gap-4">
                  <div>
                    <p className="text-2xl font-extrabold">{amazingGrace.title}</p>
                    <p className="text-[15px] text-[#6B7896]">{amazingGrace.author}</p>
                  </div>
                  <div className="shrink-0 text-right text-[15px]">
                    <p className="font-bold">Key of G</p>
                    <p className="relative mt-1.5 inline-block font-bold whitespace-nowrap text-[#D9480F]">
                      Capo 2, F shapes
                      {/* a hand-drawn pencil circle, as if marked with Apple Pencil */}
                      <svg aria-hidden viewBox="0 0 160 48" preserveAspectRatio="none" className="pointer-events-none absolute -top-2.5 -left-5 h-[calc(100%+1.25rem)] w-[calc(100%+2.5rem)]" fill="none">
                        <path d="M12 30C10 14 50 5 92 6c38 1 62 9 60 22-2 14-44 18-82 17C34 44 6 40 9 24" stroke="#D9480F" strokeWidth="2" strokeLinecap="round" vectorEffect="non-scaling-stroke" />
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
                  lyricClass="text-[17px] leading-snug sm:text-[18px]"
                />
                <p className="absolute top-[56%] -right-3 hidden w-36 rotate-3 bg-[#FFE58A] p-3 text-[15px] leading-snug shadow-md sm:block lg:-right-24">
                  Build from here. Drums in on &ldquo;precious&rdquo;.
                </p>
                <figcaption className="mt-8 flex items-center justify-between gap-3 rounded-lg bg-[#13203B] px-4 py-3 text-[15px] text-white">
                  <span className="text-white/60">Next</span>
                  <span className="font-bold">{demoSet[2].title}</span>
                  <span className="font-bold text-[#FFB38F]">{demoSet[2].key}</span>
                </figcaption>
              </figure>

              <div className="space-y-10 lg:pt-24">
                {leaderNotes.right.map((n) => (
                  <div key={n.title}>
                    <h3 className="text-lg font-bold">{n.title}</h3>
                    <p className="mt-1 text-[#4A5878]">{n.body}</p>
                  </div>
                ))}
              </div>
            </div>

            {/* Routing: the part no other chart app does */}
            <div className="mt-28 grid gap-12 lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]">
              <div>
                <h2 className={h2}>Any button. Any device. Any cue.</h2>
                <p className="mt-4 text-xl leading-relaxed text-[#4A5878]">
                  Most chart apps turn pages. {brand.name} routes MIDI. Pick what should happen and when, and it happens every Sunday without anyone touching it.
                </p>
                <p className="mt-4 text-[17px] leading-relaxed text-[#4A5878]">
                  USB, Bluetooth and network MIDI, with routes between them and a monitor that shows every message. Ableton Link and MIDI clock keep tempo with the song. Rules live in your library, so every device that shares it knows them.
                </p>
              </div>
              <figure>
                <table className="w-full border-collapse text-left">
                  <caption className="sr-only">Examples of rules</caption>
                  <thead>
                    <tr className="border-b-2 border-[#13203B] text-[15px]">
                      <th scope="col" className="w-[38%] pb-3 font-bold">When</th>
                      <th scope="col" className="pb-3 font-bold">{brand.name} sends</th>
                    </tr>
                  </thead>
                  <tbody>
                    {rules.map((r) => (
                      <tr key={r.when} className="border-b border-[#13203B]/10 align-top">
                        <th scope="row" className="py-4 pr-6 text-[17px] font-bold">{r.when}</th>
                        <td className="py-4 text-[17px] text-[#33415F]">
                          <span className="mr-2 font-bold text-[#D9480F]" aria-hidden>&rarr;</span>
                          {r.then}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </figure>
            </div>
            <Link href="/features?for=lead" className={`${more} mt-12 decoration-[#D9480F]`}>Everything for worship leaders</Link>
          </div>
        </section>

        {/* The band: free, and the way in */}
        <section id="band" className="mx-auto max-w-6xl scroll-mt-4 px-6 py-24">
          <div className="grid items-center gap-14 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
            <div>
              <h2 className={h2}>In the band? {brand.name} is free.</h2>
              <p className="mt-4 max-w-xl text-xl leading-relaxed text-[#4A5878]">
                When your leader moves on, your chart does too. No paper, no &ldquo;what song is next?&rdquo;, and no account to make.
              </p>
              <ul className="mt-10 space-y-7">
                {bandPoints.map((p) => (
                  <li key={p.title} className="flex gap-4">
                    <Dot />
                    <div>
                      <h3 className="text-lg font-bold">{p.title}</h3>
                      <p className="mt-0.5 text-[17px] text-[#4A5878]">{p.body}</p>
                    </div>
                  </li>
                ))}
              </ul>
              <div className="mt-10 flex flex-wrap items-center gap-3">
                <a href={brand.testFlightURL} className={`inline-flex h-13 items-center rounded-full bg-[#D9480F] px-7 text-lg font-bold text-white hover:bg-[#c23f0c] ${focus}`}>
                  Get it free on iPad or iPhone
                </a>
                <a href={tellLeader} className={`inline-flex h-13 items-center rounded-full px-6 text-lg font-bold ring-2 ring-[#13203B]/15 hover:bg-white ${focus}`}>
                  Tell your worship leader
                </a>
              </div>
              <Link href="/features?for=band" className={`${more} mt-8 decoration-[#D9480F]`}>Everything for the band</Link>
            </div>
            <div className="mx-auto w-full max-w-72">
              <div className="overflow-hidden rounded-[2.4rem] bg-[#13203B] p-2.5 shadow-[0_30px_70px_-30px_rgba(19,32,59,0.6)]">
                <Image
                  src="/screens/iphone-perform-chart-dark.png"
                  alt="Be Thou My Vision on iPhone in the dark stage theme, with Holy, Holy, Holy shown next."
                  width={1320}
                  height={2868}
                  sizes="288px"
                  className="rounded-[2rem]"
                />
              </div>
            </div>
          </div>
        </section>

        {/* The booth: the mix assistant */}
        <section id="booth" className="scroll-mt-4 bg-[#13203B] text-white">
          <div className="mx-auto max-w-6xl px-6 py-24">
            <div className="grid items-center gap-14 lg:grid-cols-2">
              <div>
                <h2 className={h2}>For the booth: a mix assistant.</h2>
                <p className="mt-4 text-xl leading-relaxed text-white/75">
                  Your volunteer sets the starting mix. {brand.name} listens to every channel and keeps it balanced through the service.
                </p>
                <ul className="mt-8 space-y-3 text-[17px] text-white/85">
                  {[
                    "Lifts the lead vocal, and knows who’s leading each song from the set",
                    "Brings the music down under speaking",
                    "Holds the stream at a steady loudness, and can keep the room under a limit",
                    "Moves faders slowly, only within the range you set",
                    "Never touches mutes or preamp gain, and backs off when someone moves a fader",
                  ].map((t) => (
                    <li key={t} className="flex gap-3">
                      <span className="mt-2.5 h-1.5 w-1.5 shrink-0 rounded-full bg-[#FFB38F]" aria-hidden />
                      {t}
                    </li>
                  ))}
                </ul>
                <p className="mt-6 text-[15px] text-white/55">Works with Behringer X32 and Midas M32 consoles, over the console&rsquo;s USB audio to a Mac or iPad.</p>
              </div>
              <MixDemo />
            </div>

            <h3 className="mt-24 text-3xl font-extrabold tracking-tight">And the rest of the booth, in the same app.</h3>
            <dl className="mt-8 grid gap-x-10 gap-y-6 sm:grid-cols-2 lg:grid-cols-4">
              {booth.map((b) => (
                <div key={b.name} className="border-t border-white/15 pt-4">
                  <dt className="text-lg font-bold">{b.name}</dt>
                  <dd className="mt-1 text-white/65">{b.what}</dd>
                </div>
              ))}
            </dl>
            <Link href="/features?for=booth" className={`${more} mt-12 decoration-[#FFB38F]`}>Everything for the booth</Link>
          </div>
        </section>

        {/* Works with */}
        <section id="works-with" className="mx-auto max-w-6xl scroll-mt-4 px-6 py-24">
          <div className="grid gap-12 lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]">
            <div>
              <h2 className={h2}>Plays well with your gear.</h2>
              <p className="mt-4 text-xl text-[#4A5878]">No new hardware. It connects to what your church already has.</p>
              <Link href="/features" className={`${more} mt-6 decoration-[#D9480F]`}>See every feature</Link>
            </div>
            <dl className="grid gap-x-10 gap-y-6 sm:grid-cols-2">
              {worksWith.map(([name, what]) => (
                <div key={name} className="border-t border-[#13203B]/15 pt-4">
                  <dt className="text-lg font-bold">{name}</dt>
                  <dd className="text-[#4A5878]">{what}</dd>
                </div>
              ))}
            </dl>
          </div>
        </section>

        {/* Pricing */}
        <section id="pricing" className="scroll-mt-4 bg-white">
          <div className="mx-auto max-w-6xl px-6 py-24">
            <div className="max-w-2xl">
              <h2 className="text-4xl leading-tight font-extrabold tracking-tight md:text-6xl">Free during the beta.</h2>
              <p className="mt-5 text-xl leading-relaxed text-[#4A5878]">
                Here&rsquo;s what it will cost after launch. Beta testers who stay on keep a lower founding price.
              </p>
            </div>
            <div className="mt-14 grid gap-x-10 gap-y-12 md:grid-cols-3">
              {plans.map((p) => (
                <div key={p.name} className="border-t-2 border-[#13203B] pt-6">
                  <h3 className="text-2xl font-extrabold">{p.name}</h3>
                  <p className="text-[#4A5878]">{p.who}</p>
                  <p className="mt-6 flex items-baseline gap-2">
                    <span className="text-5xl font-extrabold tracking-tight">{p.price}</span>
                    <span className="text-[#4A5878]">{p.per}</span>
                  </p>
                  <ul className="mt-6 space-y-2.5 text-[17px] text-[#33415F]">
                    {p.includes.map((i) => (
                      <li key={i} className="flex gap-3">
                        <Dot />
                        {i}
                      </li>
                    ))}
                  </ul>
                </div>
              ))}
            </div>
            <div className="mt-16 flex flex-col gap-6 rounded-2xl bg-[#F4F6FA] p-8 md:flex-row md:items-center md:justify-between">
              <p className="max-w-2xl text-lg text-[#33415F]">
                <strong className="text-[#13203B]">Never locked out before a service.</strong> If a plan lapses, your charts, sets and the stage view keep working. Only planning and production tools pause.
              </p>
              <a href={brand.testFlightURL} className={`inline-flex h-13 shrink-0 items-center justify-center rounded-full bg-[#D9480F] px-8 text-lg font-bold text-white hover:bg-[#c23f0c] ${focus}`}>
                Join the beta
              </a>
            </div>
          </div>
        </section>

        {/* Beta list: for people not ready to install yet. Shown once Resend is set up on the server. */}
        {process.env.RESEND_API_KEY && (
        <section id="updates" className="mx-auto max-w-6xl scroll-mt-4 px-6 py-24">
          <h2 className="text-4xl leading-tight font-extrabold tracking-tight">Not ready to install yet?</h2>
          <p className="mt-3 mb-8 max-w-2xl text-xl leading-relaxed text-[#4A5878]">
            Get the beta links by email, and news as {brand.name} grows.
          </p>
          <BetaSignup />
        </section>
        )}
      </main>

      <SiteFooter />
    </div>
  );
}
