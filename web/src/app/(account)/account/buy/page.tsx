import type { Metadata } from "next";
import { Suspense } from "react";
import Link from "next/link";
import { redirect } from "next/navigation";
import { BuyPlan } from "@/components/account/BuyPlan";
import { NotOpen } from "@/components/account/NotOpen";
import { focus } from "@/components/site/SiteChrome";
import { account, accountsConfigured, signedInUserID } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import { ownerSetting } from "@/lib/settings";
import { stripeConfigured } from "@/lib/stripe";

export const metadata: Metadata = { title: "Buy a plan" };

export default function BuyPage({ searchParams }: PageProps<"/account/buy">) {
  return (
    <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading&hellip;</p>}>
      <BuyBody searchParams={searchParams} />
    </Suspense>
  );
}

async function BuyBody({ searchParams }: { searchParams: PageProps<"/account/buy">["searchParams"] }) {
  if (!accountsConfigured()) return <NotOpen />;
  const id = await signedInUserID();
  if (!id) redirect("/sign-in");
  const onSale = stripeConfigured() && ((await ownerSetting("plansOnSale")) || isOwner(id));
  const a = await account(id);
  const start = (await searchParams).plan === "church" ? "church" : undefined;
  return (
    <div>
      <Link href="/account" className={`text-[15px] font-bold text-[#D9480F] hover:underline ${focus}`}>
        &larr; Your account
      </Link>
      <h1 className="mt-4 text-4xl font-extrabold tracking-tight md:text-5xl">Buy a plan</h1>
      {onSale ? (
        <>
          {!(await ownerSetting("plansOnSale")) && (
            <p className="mt-4 rounded-2xl bg-[#FFF4E5] p-4 text-[15px] font-bold text-[#7A3E00]">
              Only owners see this until plans go on sale (owner page, Settings).
            </p>
          )}
          <p className="mt-4 max-w-xl text-lg text-[#33415F]">
            Band members never need a plan: joining teams and reading sets are free.
          </p>
          <BuyPlan led={a.teams.filter((t) => t.role === "leader").map((t) => ({ id: t.id, name: t.name }))} start={start} />
        </>
      ) : (
        <p className="mt-4 max-w-xl text-lg text-[#33415F]">Plans aren&rsquo;t on sale yet. Everything is free during the beta.</p>
      )}
    </div>
  );
}
