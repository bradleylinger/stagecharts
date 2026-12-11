import type { Metadata } from "next";
import Link from "next/link";
import { HelpSearch, type SearchEntry } from "@/components/help/HelpSearch";
import { SiteFooter, SiteNav, focus } from "@/components/site/SiteChrome";
import { brand } from "@/lib/brand";
import { helpArticles, helpGroups, searchText } from "@/lib/help";

export const metadata: Metadata = {
  title: "Help",
  description: `How to do things in ${brand.name}: charts, set lists, pedals, the band, MIDI, the mixer and more.`,
};

export default function HelpIndex() {
  const groupTitle = new Map(helpGroups.map((g) => [g.id, g.title]));
  const entries: SearchEntry[] = helpArticles.map((a) => ({
    slug: a.slug,
    title: a.title,
    group: groupTitle.get(a.group) ?? "",
    summary: a.summary,
    text: searchText(a),
  }));

  return (
    <div className="bg-[#F4F6FA] text-[#13203B]">
      <SiteNav current="/help" />
      <main className="mx-auto max-w-6xl px-6 pt-10 pb-24 md:pt-16">
        <h1 className="text-5xl leading-[1.05] font-extrabold tracking-tight md:text-7xl">Help</h1>
        <p className="mt-5 max-w-2xl text-xl leading-relaxed text-[#33415F]">
          The same help that&rsquo;s in the app, where it&rsquo;s under Settings &rarr; Help &amp; questions.
        </p>

        <div className="mt-10">
          <HelpSearch entries={entries}>
            <div className="mt-14 grid gap-x-12 gap-y-12 md:grid-cols-2 lg:grid-cols-3">
              {helpGroups.map((g) => (
                <section key={g.id} aria-labelledby={`help-${g.id}`} className="border-t-2 border-[#13203B] pt-4">
                  <h2 id={`help-${g.id}`} className="text-2xl font-extrabold tracking-tight">{g.title}</h2>
                  <ul className="mt-4 space-y-2.5 text-[16px]">
                    {g.articles.map((a) => (
                      <li key={a.slug}>
                        <Link href={`/help/${a.slug}`} className={`text-[#33415F] underline decoration-[#13203B]/20 underline-offset-4 hover:text-[#13203B] hover:decoration-[#D9480F] ${focus}`}>
                          {a.title}
                        </Link>
                      </li>
                    ))}
                  </ul>
                </section>
              ))}
            </div>
          </HelpSearch>
        </div>

        <p className="mt-20 max-w-2xl text-[17px] text-[#4A5878]">
          Can&rsquo;t find it? In the app, go to Settings &rarr; Feedback and tell us what you were trying to do, or email{" "}
          <a href={`mailto:${brand.supportEmail}`} className={`font-bold text-[#13203B] underline underline-offset-4 ${focus}`}>{brand.supportEmail}</a>.
        </p>
      </main>
      <SiteFooter />
    </div>
  );
}
