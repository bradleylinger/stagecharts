import type { Metadata } from "next";
import { Suspense } from "react";
import { redirect } from "next/navigation";
import { SignOutButton } from "@clerk/nextjs";
import { DeleteAccount } from "@/components/account/DeleteAccount";
import { NotOpen } from "@/components/account/NotOpen";
import { focus } from "@/components/site/SiteChrome";
import { account, accountsConfigured, signedInUserID, type TeamRole } from "@/lib/account";
import { brand } from "@/lib/brand";

export const metadata: Metadata = { title: "Your account" };

const roleName: Record<TeamRole, string> = { leader: "Leader", band: "Band", production: "Production" };

export default function AccountPage() {
  return (
    <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading your account&hellip;</p>}>
      <AccountBody />
    </Suspense>
  );
}

async function AccountBody() {
  if (!accountsConfigured()) return <NotOpen />;
  const id = await signedInUserID();
  if (!id) redirect("/sign-in");
  const a = await account(id);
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
        <p className="mt-3 text-lg text-[#33415F]">
          {a.plan.source === "beta"
            ? "Leader, free while the beta lasts."
            : a.plan.name === "leader"
              ? "Leader."
              : "Band, free."}
        </p>
      </section>

      <section aria-labelledby="teams" className="mt-12 border-t-2 border-[#13203B] pt-4">
        <h2 id="teams" className="text-2xl font-extrabold tracking-tight">Teams</h2>
        {a.teams.length ? (
          <ul className="mt-3 space-y-2 text-lg">
            {a.teams.map((t) => (
              <li key={t.id}>
                <span className="font-bold">{t.name}</span> <span className="text-[#4A5878]">{roleName[t.role]}</span>
              </li>
            ))}
          </ul>
        ) : (
          <p className="mt-3 text-lg text-[#33415F]">You&rsquo;re not on a team yet.</p>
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
