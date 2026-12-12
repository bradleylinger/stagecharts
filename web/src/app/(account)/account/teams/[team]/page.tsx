import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { notFound } from "next/navigation";
import { NotOpen } from "@/components/account/NotOpen";
import { TeamManager } from "@/components/account/TeamManager";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { dayText } from "@/lib/days";
import { signInFirst } from "@/lib/signin";
import { teamSets } from "@/lib/sets";
import { TeamError, teamDetail } from "@/lib/teams";

export const metadata: Metadata = { title: "Your team" };

export default function TeamPage({ params }: PageProps<"/account/teams/[team]">) {
  return (
    <>
      <Link href="/account" className={`text-[15px] font-bold text-[#D9480F] hover:underline ${focus}`}>
        &larr; Your account
      </Link>
      <div className="mt-6">
        <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading the team&hellip;</p>}>
          <TeamBody params={params} />
        </Suspense>
      </div>
    </>
  );
}

async function TeamBody({ params }: { params: Promise<{ team: string }> }) {
  if (!accountsConfigured()) return <NotOpen />;
  const { team } = await params;
  const id = await signedInUserID();
  if (!id) signInFirst(`/account/teams/${team}`);
  const detail = await teamDetail(team, id).catch((e) => {
    if (e instanceof TeamError && e.status === 404) notFound();
    throw e;
  });
  const sets = await teamSets(team, id);
  const leader = detail.team.role === "leader";
  return (
    <TeamManager key={detail.team.id} initial={detail}>
      <section aria-labelledby="sets" className="mt-12 border-t-2 border-[#13203B] pt-4">
        <h2 id="sets" className="text-2xl font-extrabold tracking-tight">
          Sets
        </h2>
        {sets.length ? (
          <ul className="mt-2 divide-y divide-[#13203B]/10">
            {sets.slice(0, 8).map((s) => (
              <li key={s.id}>
                <Link href={`/band/${s.teamId}/${s.id}`} className={`flex items-baseline justify-between gap-4 py-3 text-lg hover:underline ${focus}`}>
                  <span className="font-bold">{s.name}</span>
                  <span className="shrink-0 text-[15px] text-[#4A5878]">{s.day ? dayText(s.day) : "No date"}</span>
                </Link>
              </li>
            ))}
          </ul>
        ) : (
          <p className="mt-3 max-w-xl text-[17px] text-[#33415F]">
            {leader
              ? "No sets yet. In the app, open a set in Plan and choose Send to band. Everyone on the team can then open it here."
              : "No sets yet. When a leader sends one from the app, it shows up here."}
          </p>
        )}
        {sets.length > 8 && (
          <Link href="/band" className={`mt-3 inline-block text-[15px] font-bold text-[#D9480F] hover:underline ${focus}`}>
            All sets
          </Link>
        )}
      </section>
    </TeamManager>
  );
}
