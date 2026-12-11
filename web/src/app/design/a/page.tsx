import Image from "next/image";
import { archivo } from "@/fonts/fonts";
import { brand } from "@/lib/brand";
import { StageIPad } from "./StageIPad";
import { StagePlot } from "./StagePlot";
import styles from "./a.module.css";

const worksWith = [
  "Planning Center",
  "CCLI SongSelect",
  "ProPresenter",
  "Behringer X32",
  "Midas M32",
  "Blackmagic ATEM",
  "Line 6 Helix",
  "Morningstar MC8",
  "Ableton Link",
  "MultiTracks Playback",
];

const workspaces = [
  {
    name: "Plan",
    line: "Build Sunday's set before Sunday.",
    points: ["Planning Center plans become set lists", "A key for each song, for this set only", "Bring charts from OnSong, PDFs, Word and SongSelect"],
  },
  {
    name: "Perform",
    line: "Everything you need, on one screen.",
    points: ["Transpose and capo in a tap", "Turn pages with a foot pedal or let it scroll", "Click, pads and backing tracks for every song"],
  },
  {
    name: "Production",
    line: "Front of house and the stream desk.",
    points: ["Behringer and Midas mixers, with a mix assistant", "Blackmagic ATEM switchers", "ProPresenter follows the band, or leads it"],
  },
  {
    name: "Rig",
    line: "Your gear changes when the song does.",
    points: ["Learn any MIDI pedal or controller", "Helix and Helix Stadium presets for each song", "Ableton Link and MIDI clock in time with the click"],
  },
];

const promises = [
  { title: "Works without the internet", body: "Charts, sets, band follow and every connection to your gear run on the church's own Wi-Fi. If the internet drops during the service, nothing stops." },
  { title: "Your library is backed up every day", body: "Go back to any earlier version of a song: its chart, key, notes and markings. Your songs stay on your devices and in your own cloud folder." },
  { title: "Check before you update", body: "Before you install a new iPadOS or macOS, the app tells you whether that version has been tested, so a Sunday morning update never surprises you." },
];

export default function DirectionA() {
  return (
    <div className={`${archivo.variable} font-[family-name:var(--font-archivo)] bg-[#0E1530] text-[#E7EAF3] antialiased`}>
      {/* Hero */}
      <div className={styles.spotlight}>
        <nav className="mx-auto flex max-w-7xl items-center justify-between px-6 py-6 lg:px-10" aria-label="Main">
          <a href="#" className="flex items-center gap-2.5 font-bold text-white">
            <span className="grid h-8 w-8 place-items-center rounded-lg bg-white text-[15px] font-extrabold text-[#0E1530]">
              G<sup className="text-[9px] text-[#FF6A2B]">2</sup>
            </span>
            {brand.name}
          </a>
          <ul className="hidden items-center gap-8 text-[15px] text-[#C3CAE0] md:flex">
            <li><a href="#features" className="hover:text-white">Features</a></li>
            <li><a href="#" className="hover:text-white">For worship teams</a></li>
            <li><a href="#" className="hover:text-white">Works with</a></li>
            <li><a href="#pricing" className="hover:text-white">Pricing</a></li>
            <li><a href="#" className="hover:text-white">Help</a></li>
          </ul>
          <a href={brand.testFlightURL} className="rounded-full bg-[#FF6A2B] px-5 py-2.5 text-[15px] font-semibold text-white hover:brightness-110">
            Join the beta
          </a>
        </nav>

        <header className="mx-auto grid max-w-7xl grid-cols-[minmax(0,1fr)] items-center gap-14 px-6 pt-10 pb-24 lg:grid-cols-[minmax(0,6fr)_minmax(0,7fr)] lg:px-10 lg:pt-16 lg:pb-32">
          <div>
            <h1 className="text-[clamp(2.6rem,4.7vw,4.2rem)] leading-[0.95] font-extrabold tracking-[-0.025em] text-white [font-stretch:112%]">
              <span className="block">Lead worship.</span>
              <span className="block">Not the tech.</span>
            </h1>
            <p className="mt-7 max-w-md text-lg leading-relaxed text-[#C3CAE0]">
              Charts and set lists for worship teams that also run the click, tracks, guitar presets, mixer, lyrics and cameras. Plan on Tuesday. Lead on Sunday. On iPad, iPhone and Mac.
            </p>
            <div className="mt-9 flex flex-wrap gap-3">
              <a href={brand.testFlightURL} className="inline-flex h-12 items-center rounded-full bg-[#FF6A2B] px-6 font-semibold text-white hover:brightness-110 focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#F2B661]">
                Join the iPad and iPhone beta
              </a>
              <a href={brand.macDownloadURL} className="inline-flex h-12 items-center rounded-full px-6 font-semibold text-white ring-1 ring-white/25 hover:bg-white/5">
                Download for Mac
              </a>
            </div>
            <p className="mt-5 text-sm text-[#7E88A6]">Free during the beta. Needs {brand.requirements.ios} or {brand.requirements.mac}.</p>
          </div>
          <StageIPad />
        </header>
      </div>

      {/* Works with */}
      <section aria-label="Works with" className="border-y border-white/5 bg-[#0a1027]">
        <div className="mx-auto flex max-w-7xl flex-wrap items-center gap-x-10 gap-y-3 px-6 py-7 text-[15px] text-[#8E98B6] lg:px-10">
          <span className="text-white">Works with</span>
          {worksWith.map((w) => (
            <span key={w}>{w}</span>
          ))}
        </div>
      </section>

      {/* Signature */}
      <section className="mx-auto max-w-7xl px-6 py-28 lg:px-10">
        <StagePlot />
      </section>

      {/* The room */}
      <figure className="relative h-[28rem] md:h-[36rem]">
        <Image src="/photos/church-band-warm.jpg" alt="A worship band on a warmly lit stage, seen from the congregation" fill sizes="100vw" className="object-cover object-[50%_40%]" />
        <div className="absolute inset-0 bg-gradient-to-t from-[#0E1530] via-transparent to-[#0E1530]/60" aria-hidden />
        <figcaption className="absolute inset-x-0 bottom-0 mx-auto max-w-7xl px-6 pb-12 lg:px-10">
          <p className="max-w-xl text-2xl leading-snug font-bold text-white [font-stretch:110%] md:text-3xl">
            So the person leading can look up, not down.
          </p>
        </figcaption>
      </figure>

      {/* Workspaces, on paper */}
      <section id="features" className="bg-white text-[#171B28]">
        <div className="mx-auto max-w-7xl px-6 py-28 lg:px-10">
          <h2 className="max-w-2xl text-4xl leading-[1] font-extrabold tracking-tight [font-stretch:120%] md:text-5xl">
            Four rooms, one app.
          </h2>
          <p className="mt-5 max-w-xl text-lg text-black/60">
            Each device shows only what its person needs. The leader gets everything. The band gets charts. The booth gets the desk.
          </p>
          <div className="mt-16 grid gap-x-10 gap-y-14 md:grid-cols-2 lg:grid-cols-4">
            {workspaces.map((w) => (
              <div key={w.name} className="border-t-2 border-[#171B28] pt-6">
                <h3 className="text-3xl font-extrabold [font-stretch:125%]">{w.name}</h3>
                <p className="mt-2 font-medium">{w.line}</p>
                <ul className="mt-5 space-y-2.5 text-[15px] text-black/65">
                  {w.points.map((p) => (
                    <li key={p}>{p}</li>
                  ))}
                </ul>
              </div>
            ))}
          </div>
        </div>
      </section>

      {/* Promises */}
      <section className="bg-[#F3F4F8] text-[#171B28]">
        <div className="mx-auto grid max-w-7xl gap-12 px-6 py-24 lg:grid-cols-[minmax(0,4fr)_minmax(0,8fr)] lg:px-10">
          <h2 className="text-4xl leading-[1] font-extrabold tracking-tight [font-stretch:120%]">Made for 9:00 on a Sunday.</h2>
          <dl className="grid gap-10 md:grid-cols-3">
            {promises.map((p) => (
              <div key={p.title}>
                <dt className="text-lg font-bold">{p.title}</dt>
                <dd className="mt-2 text-[15px] leading-relaxed text-black/65">{p.body}</dd>
              </div>
            ))}
          </dl>
        </div>
      </section>

      {/* Pricing and close */}
      <section id="pricing" className={styles.spotlight}>
        <div className="mx-auto max-w-7xl px-6 py-28 text-center lg:px-10">
          <h2 className="mx-auto max-w-3xl text-[clamp(2.25rem,5vw,4rem)] leading-[0.95] font-extrabold tracking-tight text-white [font-stretch:125%]">
            Free while it&rsquo;s in beta.
          </h2>
          <p className="mx-auto mt-6 max-w-lg text-lg text-[#C3CAE0]">
            Band members who follow along will always be free. Leaders and production teams will pay a fair price once it launches, and nobody gets locked out the night before a service.
          </p>
          <a href={brand.testFlightURL} className="mt-10 inline-flex h-12 items-center rounded-full bg-[#FF6A2B] px-7 font-semibold text-white hover:brightness-110">
            Join the beta
          </a>
        </div>
        <footer className="mx-auto flex max-w-7xl flex-wrap justify-between gap-4 border-t border-white/10 px-6 py-8 text-sm text-[#7E88A6] lg:px-10">
          <span>{brand.name}. Made for worship teams and the people behind them. Photo: Brett Sayles (Pexels).</span>
          <span className="flex gap-6">
            <a href="#">Help</a>
            <a href="#">Privacy</a>
            <a href={`mailto:${brand.supportEmail}`}>Contact</a>
          </span>
        </footer>
      </section>
    </div>
  );
}
