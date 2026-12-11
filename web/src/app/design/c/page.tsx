import Image from "next/image";
import { barlow, barlowCondensed as condensed } from "@/fonts/fonts";
import { brand } from "@/lib/brand";
import { RunOfShow } from "./RunOfShow";

const display = "font-[family-name:var(--font-barlow-condensed)] font-bold tracking-[-0.01em]";

const rider = [
  ["Mixers", "Behringer X32 and X Air, Midas M32", "Scenes, mutes, faders and sends. A mix assistant that keeps the band balanced."],
  ["Video", "Blackmagic ATEM switchers", "Program, preview, cuts, keys and macros, on cue with the song."],
  ["Lyrics", "ProPresenter 6, 7 and 17+", "Follows the band's song and section, or leads the band from the booth."],
  ["Guitar", "Line 6 Helix and Helix Stadium", "A preset and snapshot for each song, built for the whole set at once."],
  ["MIDI", "Morningstar MC8, pedals, any controller", "Learn a button in one press. USB, Bluetooth or the network."],
  ["Time", "Ableton Link and MIDI clock", "Everything in time with the click and the backing tracks."],
  ["Planning", "Planning Center and CCLI SongSelect", "Plans become sets. Keys and order sync both ways."],
];

const safe = [
  "Runs on your own network. No internet needed during the service.",
  "One leader. Followers never send MIDI, so nothing fires twice.",
  "Daily backups, and every earlier version of every song.",
  "A system check before you install an iPadOS or macOS update.",
  "AI assistants only touch the stage if you turn on live control.",
];

export default function DirectionC() {
  return (
    <div className={`${barlow.variable} ${condensed.variable} font-[family-name:var(--font-barlow)] bg-[#11151C] text-[#E6EAF0] antialiased`}>
      <nav className="mx-auto flex max-w-7xl items-center justify-between px-6 py-5 lg:px-10" aria-label="Main">
        <a href="#" className={`${display} flex items-center gap-2 text-2xl text-white`}>
          <span className="h-3 w-3 rounded-full bg-[#FF453A] shadow-[0_0_12px_#FF453A]" aria-hidden />
          {brand.name}
        </a>
        <ul className="hidden gap-8 text-[15px] text-[#AEB6C6] md:flex">
          <li><a href="#show" className="hover:text-white">The show</a></li>
          <li><a href="#rider" className="hover:text-white">What it controls</a></li>
          <li><a href="#safe" className="hover:text-white">Show-safe</a></li>
          <li><a href="#pricing" className="hover:text-white">Pricing</a></li>
        </ul>
        <a href={brand.testFlightURL} className="rounded-md bg-white px-4 py-2 text-[15px] font-semibold text-[#11151C] hover:bg-[#E6EAF0]">
          Join the beta
        </a>
      </nav>

      <header id="show" className="mx-auto max-w-7xl px-6 pt-14 pb-24 lg:px-10">
        <div className="grid items-end gap-10 lg:grid-cols-[minmax(0,7fr)_minmax(0,5fr)]">
          <h1 className={`${display} text-[clamp(3.25rem,8vw,7.5rem)] leading-[0.88] text-white`}>
            The set list runs the service.
          </h1>
          <div>
            <p className="text-lg leading-relaxed text-[#AEB6C6]">
              The worship leader moves to the next song. Charts, click, pads, guitar presets, mixer scenes, lyrics and cameras change with it, so the volunteers in the booth can focus on the service, not the buttons.
            </p>
            <div className="mt-7 flex flex-wrap gap-3">
              <a href={brand.testFlightURL} className="inline-flex h-12 items-center rounded-md bg-[#FF453A] px-6 font-semibold text-white hover:brightness-110">
                Join the iPad and iPhone beta
              </a>
              <a href={brand.macDownloadURL} className="inline-flex h-12 items-center rounded-md px-5 font-semibold ring-1 ring-[#2A3342] hover:bg-white/5">
                Download for Mac
              </a>
            </div>
          </div>
        </div>
        <div className="mt-16">
          <RunOfShow />
        </div>
      </header>

      <section aria-label="In the room" className="grid md:grid-cols-2">
        <figure className="relative aspect-[16/10]">
          <Image
            src="/photos/foh-fader.jpg"
            alt="A hand on a fader at a digital mixing desk"
            fill
            sizes="(min-width: 768px) 50vw, 100vw"
            className="object-cover"
          />
          <figcaption className="absolute bottom-4 left-4 rounded bg-black/60 px-3 py-1.5 text-[14px]">Front of house: scenes change with the song</figcaption>
        </figure>
        <figure className="relative aspect-[16/10]">
          <Image
            src="/photos/switcher-tbar.jpg"
            alt="A hand on a video switcher's T-bar"
            fill
            sizes="(min-width: 768px) 50vw, 100vw"
            className="object-cover"
          />
          <figcaption className="absolute bottom-4 left-4 rounded bg-black/60 px-3 py-1.5 text-[14px]">The stream: cameras cut on cue</figcaption>
        </figure>
      </section>

      <section id="rider" className="mx-auto max-w-7xl px-6 py-24 lg:px-10">
        <h2 className={`${display} text-5xl text-white md:text-6xl`}>What it controls</h2>
        <p className="mt-3 max-w-xl text-lg text-[#AEB6C6]">Your tech rider, in one app. No new hardware.</p>
        <dl className="mt-12 divide-y divide-[#2A3342] border-y border-[#2A3342]">
          {rider.map(([kind, gear, what]) => (
            <div key={kind} className="grid gap-2 py-5 md:grid-cols-[10rem_minmax(0,1fr)_minmax(0,1.3fr)] md:gap-8">
              <dt className={`${display} text-2xl text-[#FF6B62]`}>{kind}</dt>
              <dd className="font-semibold text-white">{gear}</dd>
              <dd className="text-[#AEB6C6]">{what}</dd>
            </div>
          ))}
        </dl>
      </section>

      <section id="safe" className="bg-[#161B24]">
        <div className="mx-auto grid max-w-7xl gap-12 px-6 py-24 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)] lg:px-10">
          <div>
            <h2 className={`${display} text-5xl text-white md:text-6xl`}>Show-safe by design.</h2>
            <p className="mt-3 text-lg text-[#AEB6C6]">Built for a live service, where there&rsquo;s no second take.</p>
          </div>
          <ul className="space-y-4 text-lg">
            {safe.map((s) => (
              <li key={s} className="flex gap-4">
                <span className="mt-2 h-2.5 w-2.5 shrink-0 rounded-full bg-[#30D158] shadow-[0_0_10px_#30D158]" aria-hidden />
                {s}
              </li>
            ))}
          </ul>
        </div>
      </section>

      <section id="pricing" className="mx-auto max-w-7xl px-6 py-24 lg:px-10">
        <div className="grid items-end gap-10 lg:grid-cols-2">
          <h2 className={`${display} text-[clamp(3rem,7vw,6rem)] leading-[0.9] text-white`}>Free during the beta.</h2>
          <div>
            <p className="text-lg text-[#AEB6C6]">
              Band members who follow along are always free. Leaders and production teams will pay one fair price after launch, and no one is locked out before a service.
            </p>
            <a href={brand.testFlightURL} className="mt-7 inline-flex h-12 items-center rounded-md bg-[#FF453A] px-6 font-semibold text-white hover:brightness-110">
              Join the beta
            </a>
          </div>
        </div>
      </section>

      <footer className="border-t border-[#2A3342]">
        <div className="mx-auto flex max-w-7xl flex-wrap justify-between gap-4 px-6 py-8 text-[14px] text-[#8A94A7] lg:px-10">
          <span>{brand.name}. Photos: Manuel Luikenga (Unsplash), Isaiah Ekele (Pexels).</span>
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
