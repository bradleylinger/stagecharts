import type { Metadata } from "next";
import { Suspense } from "react";
import { notFound } from "next/navigation";
import { OwnerPlans } from "@/components/admin/OwnerPlans";
import { OwnerSettings, type SettingDef } from "@/components/admin/OwnerSettings";
import { OwnerStorage } from "@/components/admin/OwnerStorage";
import { OwnerStripe } from "@/components/admin/OwnerStripe";
import { brand } from "@/lib/brand";
import { stripeConfigured, stripeStatus } from "@/lib/stripe";
import { NotOpen } from "@/components/account/NotOpen";
import { focus } from "@/components/site/SiteChrome";
import { accountsConfigured, signedInUserID } from "@/lib/account";
import { checkAppleKey } from "@/lib/apple";
import { filesConfigured } from "@/lib/files";
import { resendConfigured } from "@/lib/resend";
import { isOwner, overview } from "@/lib/owners";
import { planList } from "@/lib/plans";
import { ownerDefs, ownerSettings } from "@/lib/settings";
import { signInFirst } from "@/lib/signin";
import { storageReport } from "@/lib/storage";

export const metadata: Metadata = { title: "Owners", robots: { index: false, follow: false } };

const date = (d: Date) => d.toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
const section = "mt-12 border-t-2 border-[#13203B] pt-4";

export default function AdminPage({ searchParams }: PageProps<"/admin">) {
  return (
    <Suspense fallback={<p className="text-lg text-[#4A5878]">Loading&hellip;</p>}>
      <AdminBody searchParams={searchParams} />
    </Suspense>
  );
}

async function AdminBody({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  if (!accountsConfigured()) return <NotOpen />;
  const id = await signedInUserID();
  if (!id) signInFirst("/admin");
  if (!isOwner(id)) notFound();
  const q = typeof (await searchParams).q === "string" ? ((await searchParams).q as string).slice(0, 100) : "";
  const [values, o, apple, plans, storage] = await Promise.all([ownerSettings(), overview(q), checkAppleKey(), planList(), storageReport().catch(() => null)]);
  const planRows = plans.map((p) => ({
    ...p,
    endsAt: p.endsAt?.toISOString() ?? null,
    createdAt: p.createdAt.toISOString(),
    who: p.teamName ? `${p.teamName} (team)` : (p.userName ?? p.userEmail ?? "Someone"),
  }));
  const services = [
    { name: "Sign in with Apple key", ...apple },
    filesConfigured() ? { name: "PDF storage", ok: true, message: "Connected." } : { name: "PDF storage", ok: false, message: "No Blob store connected." },
    resendConfigured() ? { name: "Email", ok: true, message: "Connected." } : { name: "Email", ok: false, message: "RESEND_API_KEY isn't set, so no welcome emails." },
  ];
  const stripeNow = stripeConfigured() ? await stripeStatus(brand.wwwURL).catch(() => null) : { configured: false };
  const defs = Object.entries(ownerDefs).map(([key, d]) => ({ key, ...d })) as SettingDef[];

  return (
    <>
      <h1 className="text-4xl font-extrabold tracking-tight">Owners</h1>
      <p className="mt-3 max-w-xl text-lg text-[#33415F]">
        Settings for everyone who uses Cues, and a look at who&rsquo;s here. Settings only affect the website and what needs it, like
        sending sets and joining teams. Nothing here can stop the app working on its own.
      </p>

      <section aria-labelledby="settings" className={section}>
        <h2 id="settings" className="text-2xl font-extrabold tracking-tight">
          Settings
        </h2>
        <OwnerSettings defs={defs} initial={values} />
      </section>

      <section aria-labelledby="plans" className={section}>
        <h2 id="plans" className="text-2xl font-extrabold tracking-tight">
          Plans
        </h2>
        <p className="mt-2 max-w-xl text-[15px] text-[#4A5878]">
          Purchases from the App Store and Stripe show here as they come in. Give a plan to a tester or a church; grants you give can
          be ended here, purchases can&rsquo;t.
        </p>
        <OwnerPlans rows={planRows} />
      </section>

      <section aria-labelledby="stripe" className={section}>
        <h2 id="stripe" className="text-2xl font-extrabold tracking-tight">
          Stripe
        </h2>
        <OwnerStripe initial={stripeNow} />
      </section>

      <section aria-labelledby="services" className={section}>
        <h2 id="services" className="text-2xl font-extrabold tracking-tight">
          Connections
        </h2>
        <ul className="mt-2 divide-y divide-[#13203B]/10">
          {services.map((s) => (
            <li key={s.name} className="flex items-baseline gap-3 py-3">
              <span aria-hidden className={`size-3 shrink-0 rounded-full ${s.ok ? "bg-[#2F6B3A]" : "bg-[#B42318]"}`} />
              <span>
                <span className="block text-lg font-bold">{s.name}</span>
                <span className="block text-[15px] text-[#4A5878]">{s.message}</span>
              </span>
            </li>
          ))}
        </ul>
      </section>

      <section aria-labelledby="storage" className={section}>
        <h2 id="storage" className="text-2xl font-extrabold tracking-tight">
          Storage
        </h2>
        {storage ? <OwnerStorage initial={storage} /> : <p className="mt-2 text-[17px] text-[#B42318]">Couldn&rsquo;t reach file storage just now.</p>}
      </section>

      <section aria-labelledby="who" className={section}>
        <h2 id="who" className="text-2xl font-extrabold tracking-tight">
          People and teams
        </h2>
        <p className="mt-2 text-lg">
          {o.totals.people} {o.totals.people === 1 ? "person" : "people"}, {o.totals.teams} {o.totals.teams === 1 ? "team" : "teams"},{" "}
          {o.totals.sets} {o.totals.sets === 1 ? "set" : "sets"} sent
        </p>
        <form action="/admin" className="mt-4 flex max-w-xl gap-3">
          <label htmlFor="q" className="sr-only">
            Find a person or team
          </label>
          <input
            id="q"
            name="q"
            defaultValue={q}
            placeholder="Name, email or team"
            className={`min-w-0 flex-1 rounded-full border-2 border-[#13203B]/20 bg-white px-5 py-2.5 text-[17px] ${focus}`}
          />
          <button className={`rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] ${focus}`}>Find</button>
        </form>

        <h3 className="mt-8 text-xl font-extrabold">{q ? "People matching" : "Newest people"}</h3>
        {o.people.length ? (
          <ul className="mt-2 divide-y divide-[#13203B]/10">
            {o.people.map((p) => (
              <li key={p.id} className="py-3">
                <p className="text-lg font-bold">{p.name ?? p.email ?? p.id}</p>
                <p className="text-[15px] text-[#4A5878]">
                  {[p.name && p.email, `joined ${date(p.createdAt)}`, `last seen ${date(p.seenAt)}`, `${p.teams} ${p.teams === 1 ? "team" : "teams"}`]
                    .filter(Boolean)
                    .join(", ")}
                </p>
                <p className="text-[13px] text-[#4A5878]">{p.id}</p>
              </li>
            ))}
          </ul>
        ) : (
          <p className="mt-2 text-[17px] text-[#33415F]">Nobody matches.</p>
        )}

        <h3 className="mt-8 text-xl font-extrabold">{q ? "Teams matching" : "Newest teams"}</h3>
        {o.teams.length ? (
          <ul className="mt-2 divide-y divide-[#13203B]/10">
            {o.teams.map((t) => (
              <li key={t.id} className="py-3">
                <p className="text-lg font-bold">{t.name}</p>
                <p className="text-[15px] text-[#4A5878]">
                  {t.members} {t.members === 1 ? "member" : "members"}, {t.sets} {t.sets === 1 ? "set" : "sets"}, started {date(t.createdAt)}
                </p>
                <p className="text-[13px] text-[#4A5878]">{t.id}</p>
              </li>
            ))}
          </ul>
        ) : (
          <p className="mt-2 text-[17px] text-[#33415F]">No teams match.</p>
        )}
      </section>
    </>
  );
}
