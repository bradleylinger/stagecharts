import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { BandBar } from "@/components/band/BandBar";
import { DeleteSet } from "@/components/band/DeleteSet";
import { NotOpen } from "@/components/account/NotOpen";
import { RequestTime } from "@/components/band/RequestTime";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { storedTracks } from "@/lib/audio";
import { dayText } from "@/lib/days";
import { bandSetOnce } from "@/lib/sets";
import { signInFirst } from "@/lib/signin";
import { TeamError } from "@/lib/teams";

export async function generateMetadata({ params }: PageProps<"/band/[team]/[set]">): Promise<Metadata> {
  const { team, set } = await params;
  const id = accountsConfigured() ? await signedInUserID() : null;
  const s = id ? await bandSetOnce(team, set, id).catch(() => null) : null;
  return { title: s?.name ?? "Set" };
}

export default function SetPage({ params }: PageProps<"/band/[team]/[set]">) {
  return (
    <>
      <RequestTime />
      <BandBar back={{ href: "/band", label: "Your sets" }} />
      <main className="mx-auto w-full max-w-3xl flex-1 px-5 pt-8 pb-24">
        <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading the set&hellip;</p>}>
          <SetBody params={params} />
        </Suspense>
      </main>
    </>
  );
}

async function SetBody({ params }: { params: Promise<{ team: string; set: string }> }) {
  if (!accountsConfigured()) return <NotOpen />;
  const { team, set } = await params;
  const id = await signedInUserID();
  if (!id) signInFirst(`/band/${team}/${set}`);
  const s = await bandSetOnce(team, set, id).catch((e) => {
    if (e instanceof TeamError && e.status === 404) notFound();
    throw e;
  });
  // Practice tracks that reached the website, so a song only says it has tracks people can play.
  const stored = await storedTracks(s.items.flatMap((i) => (i.kind === "song" ? (i.tracks ?? []).map((t) => t.sha256) : [])));
  const playable = (tracks?: { sha256: string }[]) => (tracks ?? []).filter((t) => stored.has(t.sha256)).length;
  let n = 0;

  return (
    <div>
      <p className="text-[15px] font-bold text-[#4A5878]">{s.teamName}</p>
      <h1 className="mt-1 text-4xl font-extrabold tracking-tight break-words">{s.name}</h1>
      <p className="mt-2 text-lg text-[#33415F]">
        {s.day ? dayText(s.day) : "No date"}
        {s.sentBy ? `. Sent by ${s.sentBy.split(" ")[0]}` : ""}.
      </p>

      <ol className="mt-8 border-t-2 border-[#13203B]">
        {s.items.map((it) =>
          it.kind === "moment" ? (
            <li key={it.id} className="border-b border-[#13203B]/10 py-3 pl-12">
              <p className="text-[17px] font-bold text-[#4A5878]">{it.title}</p>
              {it.notes && <p className="mt-1 text-[15px] whitespace-pre-wrap text-[#4A5878]">{it.notes}</p>}
            </li>
          ) : (
            <li key={it.id} className="border-b border-[#13203B]/10">
              <Link href={`/band/${s.teamId}/${s.id}/${it.id}`} className={`flex items-baseline gap-4 py-4 hover:bg-white ${focus}`}>
                <span className="w-8 shrink-0 text-right text-lg font-bold text-[#4A5878] tabular-nums">{++n}</span>
                <span className="min-w-0 flex-1">
                  <span className="block text-xl font-bold break-words">{it.title}</span>
                  {it.artist && <span className="block text-[15px] text-[#4A5878]">{it.artist}</span>}
                </span>
                <span className="shrink-0 text-right text-[15px] text-[#33415F]">
                  {it.key && <span className="block font-bold">{it.key}</span>}
                  {it.tempo && <span className="block">{it.tempo} BPM</span>}
                  {!it.chords.length && it.pdf && <span className="block">PDF</span>}
                  {playable(it.tracks) > 0 && <span className="block">{playable(it.tracks) === 1 ? "1 track" : `${playable(it.tracks)} tracks`}</span>}
                </span>
              </Link>
            </li>
          ),
        )}
      </ol>

      {s.canSend && <DeleteSet teamId={s.teamId} setId={s.id} name={s.name} />}
    </div>
  );
}
