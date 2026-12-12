import type { Metadata } from "next";
import Link from "next/link";
import { notFound, permanentRedirect } from "next/navigation";
import { HelpBody } from "@/components/help/HelpBody";
import { SiteFooter, SiteNav, focus } from "@/components/site/SiteChrome";
import { brand } from "@/lib/brand";
import { helpArticle, helpArticles, helpGroups } from "@/lib/help";

export function generateStaticParams() {
  return helpArticles.map((a) => ({ slug: a.slug }));
}

export async function generateMetadata({ params }: PageProps<"/help/[slug]">): Promise<Metadata> {
  const a = helpArticle((await params).slug);
  if (!a) return {};
  return { title: a.title, description: a.summary.length > 160 ? `${a.summary.slice(0, 157).trimEnd()}…` : a.summary };
}

export default async function HelpArticlePage({ params }: PageProps<"/help/[slug]">) {
  const slug = (await params).slug;
  const a = helpArticle(slug);
  if (!a) {
    // Addresses from before the app's rename (…-stagecharts-…) go to the same article's address now.
    const renamed = slug.replaceAll("stagecharts", "cues");
    if (renamed !== slug && helpArticle(renamed)) permanentRedirect(`/help/${renamed}`);
    notFound();
  }
  const group = helpGroups.find((g) => g.id === a.group);
  const others = group?.articles.filter((o) => o.slug !== a.slug) ?? [];

  return (
    <div className="bg-[#F4F6FA] text-[#13203B]">
      <SiteNav current="/help" />
      <main className="mx-auto grid max-w-6xl gap-16 px-6 pt-8 pb-24 md:pt-12 lg:grid-cols-[minmax(0,1fr)_17rem]">
        <article className="max-w-2xl">
          <p className="text-[15px] text-[#4A5878]">
            <Link href="/help" className={`underline underline-offset-4 hover:text-[#13203B] ${focus}`}>Help</Link>
            {group && <span> / {group.title}</span>}
          </p>
          <h1 className="mt-4 text-4xl leading-tight font-extrabold tracking-tight md:text-5xl">{a.title}</h1>
          <div className="mt-8">
            <HelpBody blocks={a.blocks} />
          </div>
          <p className="mt-14 border-t border-[#13203B]/10 pt-6 text-[16px] text-[#4A5878]">
            Didn&rsquo;t work? In the app, go to Settings &rarr; Feedback and say what happened, or email{" "}
            <a href={`mailto:${brand.supportEmail}`} className={`font-bold text-[#13203B] underline underline-offset-4 ${focus}`}>{brand.supportEmail}</a>.
          </p>
        </article>

        {others.length > 0 && (
          <nav aria-label={`More in ${group?.title}`} className="lg:pt-10">
            <h2 className="border-t-2 border-[#13203B] pt-4 text-lg font-extrabold">More in {group?.title}</h2>
            <ul className="mt-3 space-y-2.5 text-[15px]">
              {others.map((o) => (
                <li key={o.slug}>
                  <Link href={`/help/${o.slug}`} className={`text-[#33415F] underline decoration-[#13203B]/20 underline-offset-4 hover:text-[#13203B] hover:decoration-[#D9480F] ${focus}`}>
                    {o.title}
                  </Link>
                </li>
              ))}
            </ul>
          </nav>
        )}
      </main>
      <SiteFooter />
    </div>
  );
}
