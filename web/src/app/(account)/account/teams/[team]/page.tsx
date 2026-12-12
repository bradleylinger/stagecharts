import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { notFound, redirect } from "next/navigation";
import { NotOpen } from "@/components/account/NotOpen";
import { TeamManager } from "@/components/account/TeamManager";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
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
  const id = await signedInUserID();
  if (!id) redirect("/sign-in");
  const { team } = await params;
  const detail = await teamDetail(team, id).catch((e) => {
    if (e instanceof TeamError && e.status === 404) notFound();
    throw e;
  });
  return <TeamManager key={detail.team.id} initial={detail} />;
}
