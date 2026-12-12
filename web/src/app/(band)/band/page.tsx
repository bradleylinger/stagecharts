import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { BandBar } from "@/components/band/BandBar";
import { NotOpen } from "@/components/account/NotOpen";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { dayText, groupByDay, serviceToday } from "@/lib/days";
import { bandSets } from "@/lib/sets";
import { signInFirst } from "@/lib/signin";
import { teamsOf } from "@/lib/teams";

export const metadata: Metadata = { title: "Your sets" };

export default function BandPage() {
  return (
    <>
      <BandBar />
      <main className="mx-auto w-full max-w-3xl flex-1 px-5 pt-8 pb-24">
        <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading your sets&hellip;</p>}>
          <Sets />
        </Suspense>
      </main>
    </>
  );
}

async function Sets() {
  if (!accountsConfigured()) return <NotOpen />;
  const id = await signedInUserID();
  if (!id) signInFirst("/band");
  const [sets, teams] = await Promise.all([bandSets(id), teamsOf(id)]);
  const groups = groupByDay(sets, serviceToday());
  const manyTeams = teams.length > 1;

  return (
    <div>
      <h1 className="text-4xl font-extrabold tracking-tight">Your sets</h1>
      {!teams.length ? (
        <p className="mt-4 max-w-xl text-lg text-[#33415F]">
          You&rsquo;re not on a team yet. Open the invite link your leader sent you, or start a team from{" "}
          <Link href="/account" className={`font-bold text-[#D9480F] underline ${focus}`}>
            your account
          </Link>
          .
        </p>
      ) : !sets.length ? (
        <p className="mt-4 max-w-xl text-lg text-[#33415F]">
          No sets yet. When a leader uses Send to band in the app, the set shows up here with its charts.
        </p>
      ) : (
        <>
          <Group title="Coming up" sets={groups.upcoming} manyTeams={manyTeams} />
          <Group title="Earlier" sets={groups.earlier} manyTeams={manyTeams} />
          <Group title="No date" sets={groups.undated} manyTeams={manyTeams} />
        </>
      )}
    </div>
  );
}

function Group({ title, sets, manyTeams }: { title: string; sets: Awaited<ReturnType<typeof bandSets>>; manyTeams: boolean }) {
  if (!sets.length) return null;
  return (
    <section aria-label={title} className="mt-10">
      <h2 className="border-b-2 border-[#13203B] pb-2 text-xl font-extrabold tracking-tight">{title}</h2>
      <ul className="divide-y divide-[#13203B]/10">
        {sets.map((s) => (
          <li key={`${s.teamId}/${s.id}`}>
            <Link href={`/band/${s.teamId}/${s.id}`} className={`block py-4 hover:bg-white ${focus}`}>
              <span className="block text-xl font-bold">{s.name}</span>
              <span className="mt-1 block text-[15px] text-[#4A5878]">
                {[s.day ? dayText(s.day) : null, `${s.songCount} song${s.songCount === 1 ? "" : "s"}`, manyTeams ? s.teamName : null]
                  .filter(Boolean)
                  .join(", ")}
              </span>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}
