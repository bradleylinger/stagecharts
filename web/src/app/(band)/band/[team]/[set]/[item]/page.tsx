import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { ChartView } from "@/components/band/ChartView";
import { NotOpen } from "@/components/account/NotOpen";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { bandView } from "@/lib/bandview";
import { pdfStored } from "@/lib/files";
import { bandSet } from "@/lib/sets";
import { signInFirst } from "@/lib/signin";
import { TeamError } from "@/lib/teams";

export const metadata: Metadata = { title: "Song" };

export default function SongPage({ params }: PageProps<"/band/[team]/[set]/[item]">) {
  return (
    <Suspense fallback={<p className="p-6 text-lg text-[#4A5878]">Loading the chart&hellip;</p>}>
      <SongBody params={params} />
    </Suspense>
  );
}

async function SongBody({ params }: { params: Promise<{ team: string; set: string; item: string }> }) {
  if (!accountsConfigured()) return <NotOpen />;
  const { team, set, item } = await params;
  const id = await signedInUserID();
  if (!id) signInFirst(`/band/${team}/${set}/${item}`);
  const [s, view] = await Promise.all([
    bandSet(team, set, id).catch((e) => {
      if (e instanceof TeamError && e.status === 404) notFound();
      throw e;
    }),
    bandView(id),
  ]);
  const songs = s.items.filter((i) => i.kind === "song");
  const at = songs.findIndex((i) => i.id === item.toLowerCase());
  if (at < 0) notFound();
  const song = songs[at];
  const hasPDF = song.pdf ? await pdfStored(song.pdf.sha256) : false;
  const href = (i: number) => (songs[i] ? `/band/${s.teamId}/${s.id}/${songs[i].id}` : null);

  return (
    <ChartView
      key={song.id}
      songID={song.songID}
      title={song.title}
      chords={song.chords}
      words={song.words}
      notes={song.notes}
      pdfURL={song.pdf && hasPDF ? `/api/v1/teams/${s.teamId}/sets/${s.id}/files/${song.pdf.sha256}` : null}
      pdfMissing={Boolean(song.pdf) && !hasPDF}
      view={view}
      back={{ href: `/band/${s.teamId}/${s.id}`, label: s.name }}
      prev={href(at - 1)}
      next={href(at + 1)}
      position={`${at + 1} of ${songs.length}`}
    />
  );
}
