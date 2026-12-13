import type { Metadata } from "next";
import { Suspense } from "react";
import Link from "next/link";
import { redirect } from "next/navigation";
import { SignOutButton } from "@clerk/nextjs";
import { DeleteAccount } from "@/components/account/DeleteAccount";
import { NotOpen } from "@/components/account/NotOpen";
import { StartTeam } from "@/components/account/StartTeam";
import { focus } from "@/components/site/SiteChrome";
import { ManagePlan } from "@/components/account/BuyPlan";
import { account, accountsConfigured, ensureUser, signedInUserID, type TeamRole } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import { ownerSetting } from "@/lib/settings";
import { stripeConfigured } from "@/lib/stripe";
import { brand } from "@/lib/brand";

export const metadata: Metadata = { title: "Your account" };

const roleName: Record<TeamRole, string> = { leader: "Leader", band: "Band", production: "Production" };

export default function AccountPage({ searchParams }: PageProps<"/account">) {
  return (
    <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading your account&hellip;</p>}>
      <AccountBody searchParams={searchParams} />
    </Suspense>
  );
}

async function AccountBody({ searchParams }: { searchParams: PageProps<"/account">["searchParams"] }) {
  if (!accountsConfigured()) return <NotOpen />;
  const id = await signedInUserID();
  if (!id) redirect("/sign-in");
  const a = await account(id);
  const bought = (await searchParams).bought === "1";
  const billing = Boolean((await ensureUser(id)).stripeCustomerId) && stripeConfigured();
  const onSale = stripeConfigured() && ((await ownerSetting("plansOnSale")) || isOwner(id));
  const paid = a.plan.source === "stripe" || a.plan.source === "apple" || (a.plan.source === "team" && a.plan.name === "leader");
  const button = `rounded-full px-5 py-2.5 text-[15px] font-bold ${focus}`;

  return (
    <div>
      <h1 className="text-4xl font-extrabold tracking-tight md:text-5xl">Your account</h1>
      <p className="mt-4 text-lg text-[#33415F]">
        {a.user.name ? `${a.user.name}, ` : ""}
        {a.user.email ?? "signed in"}
      </p>

      <section aria-labelledby="plan" className="mt-12 border-t-2 border-[#13203B] pt-4">
        <h2 id="plan" className="text-2xl font-extrabold tracking-tight">Plan</h2>
        <p className="mt-3 text-lg text-[#33415F]">{planLine(a.plan)}</p>
        {bought && (
          <p role="status" className="mt-3 rounded-2xl bg-[#E9F5EC] p-4 text-[15px] font-bold text-[#2F6B3A]">
            Thanks! Your payment went through. If your plan doesn&rsquo;t show here yet, reload in a few seconds.
          </p>
        )}
        {a.plan.source === "apple" && (
          <p className="mt-1 text-[15px] text-[#4A5878]">Bought in the App Store. Change or cancel it in Settings on your iPad or iPhone: your name, then Subscriptions.</p>
        )}
        {billing && <ManagePlan />}
        {onSale && !paid && (
          <Link href="/account/buy" className={`mt-4 inline-block rounded-full bg-[#D9480F] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#b93c0b] ${focus}`}>
            Buy a plan
          </Link>
        )}
      </section>

      <section aria-labelledby="teams" className="mt-12 border-t-2 border-[#13203B] pt-4">
        <h2 id="teams" className="text-2xl font-extrabold tracking-tight">Teams</h2>
        {a.teams.length > 0 && (
          <ul className="mt-2 divide-y divide-[#13203B]/10">
            {a.teams.map((t) => (
              <li key={t.id}>
                <Link href={`/account/teams/${t.id}`} className={`flex items-baseline justify-between gap-4 py-3 text-lg hover:underline ${focus}`}>
                  <span className="font-bold">{t.name}</span>
                  <span className="text-[15px] font-bold text-[#4A5878]">{roleName[t.role]}</span>
                </Link>
              </li>
            ))}
          </ul>
        )}
        {a.teams.length > 0 && (
          <Link href="/band" className={`mt-5 inline-block rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] ${focus}`}>
            See your sets
          </Link>
        )}
        {!a.teams.some((t) => t.role === "leader") && (
          <>
            <p className="mt-3 max-w-xl text-lg text-[#33415F]">
              {a.teams.length
                ? "Lead a band of your own? Start a team and send your players the link."
                : "Start a team, then send your band the link. They join by opening it and signing in. If someone sent you an invite link, open that instead."}
            </p>
            <StartTeam />
          </>
        )}
      </section>

      <section aria-labelledby="leave" className="mt-12 border-t-2 border-[#13203B] pt-4">
        <h2 id="leave" className="text-2xl font-extrabold tracking-tight">Sign out or delete</h2>
        <p className="mt-3 max-w-xl text-[17px] text-[#33415F]">
          {brand.name} keeps working on your devices either way. Your charts and sets stay where they are.
        </p>
        <div className="mt-5 flex flex-wrap items-start gap-3">
          <SignOutButton>
            <button type="button" className={`${button} bg-[#13203B] text-white hover:bg-[#1f2f52]`}>
              Sign out
            </button>
          </SignOutButton>
          <DeleteAccount />
        </div>
      </section>
    </div>
  );
}

const longDay = (iso: string) =>
  new Date(iso).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "America/Chicago" });

/** The plan in a sentence: what it is, where it comes from, and when it renews or ends. */
function planLine(p: Awaited<ReturnType<typeof account>>["plan"]): string {
  if (p.source === "beta") return p.until ? `Leader, free during the beta, until ${longDay(p.until)}.` : "Leader, free while the beta lasts.";
  if (p.name === "band" && p.source === "team" && p.team) return `Production tools, through ${p.team.name}'s Church team plan.`;
  if (p.name === "band") return "Band, free. Joining teams and reading sets are always free.";
  const name = p.tier === "church" ? "Church team" : "Leader";
  const from = p.source === "team" && p.team ? `${name}, through ${p.team.name}, as one of its leaders.` : p.source === "grant" ? `${name}, given by Cues.` : `${name}.`;
  const when = p.until ? ` ${p.renews ? "Renews" : "Ends"} ${longDay(p.until)}.` : "";
  return from + when;
}
