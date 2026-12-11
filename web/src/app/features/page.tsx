import type { Metadata } from "next";
import { FeatureList } from "@/components/features/FeatureList";
import { SiteFooter, SiteNav, focus } from "@/components/site/SiteChrome";
import { brand } from "@/lib/brand";
import { featureCount } from "@/lib/features";

export const metadata: Metadata = {
  title: "Features",
  description: `Everything ${brand.name} does for worship leaders, the band and the booth: charts, sets, Planning Center, pedals, click and tracks, MIDI routing, the mix assistant and more.`,
};

export default function FeaturesPage() {
  return (
    <div className="bg-[#F4F6FA] text-[#13203B]">
      <SiteNav current="/features" />

      <main>
        <header className="mx-auto max-w-6xl px-6 pt-10 pb-12 md:pt-16">
          <h1 className="max-w-4xl text-5xl leading-[1.05] font-extrabold tracking-tight md:text-7xl">Everything {brand.name} does, on one page.</h1>
          <p className="mt-6 max-w-2xl text-xl leading-relaxed text-[#33415F]">
            All {featureCount} features, from the chart on the stand to the faders in the booth. Pick your part to see what&rsquo;s for you, or search for the gear you have.
          </p>
          <p className="mt-3 text-[15px] text-[#6B7896]">
            One app on iPad, iPhone and Mac. Needs {brand.requirements.ios} or {brand.requirements.mac}.
          </p>
        </header>

        <FeatureList />

        <section className="bg-[#13203B] text-white">
          <div className="mx-auto flex max-w-6xl flex-col gap-8 px-6 py-20 md:flex-row md:items-center md:justify-between">
            <div className="max-w-2xl">
              <h2 className="text-4xl leading-tight font-extrabold tracking-tight">Try all of it free during the beta.</h2>
              <p className="mt-3 text-xl text-white/75">Band members stay free after launch.</p>
            </div>
            <div className="flex flex-wrap gap-3">
              <a href={brand.testFlightURL} className={`inline-flex h-13 items-center rounded-full bg-[#D9480F] px-7 text-lg font-bold text-white hover:bg-[#c23f0c] ${focus}`}>
                Join the beta on iPad or iPhone
              </a>
              <a href={brand.macDownloadURL} className={`inline-flex h-13 items-center rounded-full px-6 text-lg font-bold ring-2 ring-white/25 hover:bg-white/10 ${focus}`}>
                Get it for Mac
              </a>
            </div>
          </div>
        </section>
      </main>

      <SiteFooter />
    </div>
  );
}
