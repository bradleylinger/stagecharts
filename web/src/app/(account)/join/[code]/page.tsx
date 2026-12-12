import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { SignIn } from "@clerk/nextjs";
import { JoinTeam } from "@/components/account/JoinTeam";
import { NotOpen } from "@/components/account/NotOpen";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { brand } from "@/lib/brand";
import { invitePreview, teamsOf } from "@/lib/teams";

export const metadata: Metadata = { title: "Join a team" };

// Where an invite link lands. Signed out: the team's name and a sign-in box that comes back here. Signed in: one
// button to join. Joining is a button, not automatic, so a link preview or a stray tap never adds anyone.

export default function JoinPage({ params }: PageProps<"/join/[code]">) {
  return (
    <Suspense fallback={<p className="text-lg text-[#4A5878]">Opening the invite&hellip;</p>}>
      <JoinBody params={params} />
    </Suspense>
  );
}

async function JoinBody({ params }: { params: Promise<{ code: string }> }) {
  if (!accountsConfigured()) return <NotOpen />;
  const { code } = await params;
  const invite = await invitePreview(code);
  if (!invite)
    return (
      <div>
        <h1 className="text-4xl font-extrabold tracking-tight md:text-5xl">This invite link doesn&rsquo;t work anymore</h1>
        <p className="mt-4 max-w-xl text-lg text-[#33415F]">
          Your leader may have made a new one. Ask them to send you the link again.
        </p>
      </div>
    );

  const who = invite.leader ? `${invite.leader} invited you to` : "You're invited to";
  const id = await signedInUserID();
  if (!id)
    return (
      <div className="flex flex-col items-center text-center">
        <h1 className="text-4xl font-extrabold tracking-tight md:text-5xl">Join {invite.team.name}</h1>
        <p className="mt-4 max-w-xl text-lg text-[#33415F]">
          {who} the team on {brand.name}. Sign in or make an account to join; it takes about 20 seconds.
        </p>
        <div className="mt-8">
          <SignIn routing="hash" withSignUp forceRedirectUrl={`/join/${code}`} signUpForceRedirectUrl={`/join/${code}`} />
        </div>
      </div>
    );

  const already = (await teamsOf(id)).some((t) => t.id === invite.team.id);
  return (
    <div>
      <h1 className="text-4xl font-extrabold tracking-tight md:text-5xl">
        {already ? `You're on ${invite.team.name}` : `Join ${invite.team.name}`}
      </h1>
      {already ? (
        <Link href={`/account/teams/${invite.team.id}`} className={`mt-6 inline-block text-lg font-bold text-[#D9480F] hover:underline ${focus}`}>
          See the team
        </Link>
      ) : (
        <>
          <p className="mt-4 max-w-xl text-lg text-[#33415F]">{who} the team. You&rsquo;ll join as band, and you&rsquo;ll see the sets your leaders send.</p>
          <JoinTeam code={code} />
        </>
      )}
      <p className="mt-10 max-w-xl text-[15px] text-[#4A5878]">
        On your iPad, iPhone or Mac, open {brand.name}, go to Settings &rarr; Account and sign in with the same account.
      </p>
    </div>
  );
}
