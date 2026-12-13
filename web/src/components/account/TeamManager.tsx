"use client";

import { useRouter } from "next/navigation";
import { useId, useState } from "react";
import { focus } from "@/components/site/SiteChrome";
import { call } from "./call";

type Role = "leader" | "band" | "production";
type Member = { id: string; name: string | null; email: string | null; role: Role; you: boolean };
export type Detail = {
  team: { id: string; name: string; role: Role };
  members: Member[];
  invite?: { code: string; url: string } | null;
  settings: { sendSets: SendSets; sendSetsChosen?: boolean };
  can: { sendSets: boolean; manage: boolean };
  plan?: {
    receives: boolean;
    from: "team" | "leader" | "beta" | "none";
    until?: string | null;
    renews?: boolean;
    seats?: { leaders: number; production: number };
  };
};

const longDay = (iso: string) =>
  new Date(iso).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "America/Chicago" });

const count = (n: number, one: string, many: string) => `${n === 1 ? "first" : `first ${n}`} ${n === 1 ? one : many}`;

/** Who the Church team plan covers, in a sentence. */
function seatText(s?: { leaders: number; production: number }): string {
  if (!s) return "";
  const leaders = count(s.leaders, "leader", "leaders");
  return s.production > 0
    ? ` It covers the ${leaders} and the ${count(s.production, "production member", "production members")} to join.`
    : ` It covers the ${leaders} to join.`;
}

/** For leaders: what lets the team receive new sets. Sets already sent stay readable whatever this says. */
function planText(p: NonNullable<Detail["plan"]>): string {
  if (p.from === "team") return `This team has the Church team plan${p.until ? `, which ${p.renews ? "renews" : "ends"} ${longDay(p.until)}` : ""}.${seatText(p.seats)}`;
  if (p.from === "leader") return "A leader of this team has a Leader plan, so the team can receive new sets.";
  if (p.from === "beta") return `Free during the beta${p.until ? `, until ${longDay(p.until)}` : ""}: this team can receive new sets.`;
  return "No leader here has a plan, so sending new sets is paused. Everything already sent stays on the band's page.";
}
type SendSets = "leaders" | "leaders-production";

const roleName: Record<Role, string> = { leader: "Leader", band: "Band", production: "Production" };
const button = `rounded-full px-5 py-2.5 text-[15px] font-bold disabled:opacity-60 ${focus}`;
const dark = `${button} bg-[#13203B] text-white hover:bg-[#1f2f52]`;
const outline = `${button} border-2 border-[#13203B]/20 text-[#13203B] hover:border-[#13203B]`;
const danger = `${button} bg-[#B42318] text-white hover:bg-[#8f1c13]`;
const quiet = `${button} text-[#13203B] hover:underline`;
const section = "mt-12 border-t-2 border-[#13203B] pt-4";
const youAre: Record<Role, string> = {
  leader: "You lead this team: you send it sets and choose who's on it.",
  band: "You're in the band. You'll see the sets your leaders send.",
  production: "You're on production. You'll see the sets your leaders send.",
};
const sendChoices: { value: SendSets; label: string; help: string }[] = [
  { value: "leaders", label: "Leaders only", help: "Band and production see the sets." },
  { value: "leaders-production", label: "Leaders and production", help: "Handy when your booth builds the set." },
];

/** Everything on a team page that changes something. Each change goes to the API and shows the team it answers. */
/** `children` is the team's sets, drawn on the server, shown under the team's name. */
export function TeamManager({ initial, children }: { initial: Detail; children?: React.ReactNode }) {
  const router = useRouter();
  const [d, setD] = useState(initial);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [asking, setAsking] = useState<string | null>(null); // which confirmation is open
  const leader = d.team.role === "leader";
  const base = `/api/v1/teams/${d.team.id}`;

  /** Runs one change; true when it worked, else the server's message is shown. */
  async function run(work: () => Promise<void>): Promise<boolean> {
    setBusy(true);
    setError("");
    try {
      await work();
      setAsking(null);
      return true;
    } catch (e) {
      setError(e instanceof Error ? e.message : "Something went wrong. Try again.");
      return false;
    } finally {
      setBusy(false);
    }
  }
  const update = (path: string, method: string, json?: unknown) => run(async () => setD(await call<Detail>(path, method, json)));
  const leave = (path: string, method: string) =>
    run(async () => {
      await call(path, method);
      router.push("/account");
      router.refresh();
    });

  const me = d.members.find((m) => m.you);

  return (
    <div>
      <TeamName name={d.team.name} editable={leader} busy={busy} onSave={(name) => update(base, "PATCH", { name })} />
      <p className="mt-3 text-lg text-[#33415F]">
        {d.team.role === "production" && d.can.sendSets ? "You're on production. You can send this team sets, too." : youAre[d.team.role]}
      </p>

      {error && (
        <p role="alert" className="mt-6 rounded-2xl border-2 border-[#B42318]/30 bg-white p-4 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}

      {children}

      {leader && d.invite !== undefined && (
        <section aria-labelledby="invite" className={section}>
          <h2 id="invite" className="text-2xl font-extrabold tracking-tight">
            Invite link
          </h2>
          {d.invite ? (
            <>
              <p className="mt-3 max-w-xl text-[17px] text-[#33415F]">
                Send this to your band by text or group chat. Opening it asks them to sign in, then adds them to the team as band.
              </p>
              <InviteLink url={d.invite.url} />
              {asking === "new-link" ? (
                <Confirm
                  question="Make a new link? The current one stops working, so anyone who hasn't joined yet will need the new one."
                  yes="Make a new link"
                  busy={busy}
                  onYes={() => update(`${base}/invite`, "POST")}
                  onNo={() => setAsking(null)}
                />
              ) : (
                <div className="mt-4 flex flex-wrap gap-3">
                  <button type="button" disabled={busy} onClick={() => setAsking("new-link")} className={outline}>
                    Make a new link&hellip;
                  </button>
                  <button type="button" disabled={busy} onClick={() => update(`${base}/invite`, "DELETE")} className={quiet}>
                    Turn the link off
                  </button>
                </div>
              )}
            </>
          ) : (
            <>
              <p className="mt-3 max-w-xl text-[17px] text-[#33415F]">The invite link is off, so nobody new can join.</p>
              <button type="button" disabled={busy} onClick={() => update(`${base}/invite`, "POST")} className={`mt-4 ${dark}`}>
                Turn on a new link
              </button>
            </>
          )}
        </section>
      )}

      <section aria-labelledby="members" className={section}>
        <h2 id="members" className="text-2xl font-extrabold tracking-tight">
          Members
        </h2>
        <ul className="mt-2 divide-y divide-[#13203B]/10">
          {d.members.map((m) => (
            <li key={m.id} className="flex flex-wrap items-center gap-x-4 gap-y-2 py-3">
              <div className="min-w-0 flex-1">
                <p className="truncate text-lg font-bold">
                  {m.name ?? m.email ?? "A member"}
                  {m.you && <span className="font-normal text-[#4A5878]"> (you)</span>}
                </p>
                {m.name && m.email && <p className="truncate text-[15px] text-[#4A5878]">{m.email}</p>}
              </div>
              {leader ? (
                <>
                  <label className="sr-only" htmlFor={`role-${m.id}`}>
                    Role for {m.name ?? m.email ?? "this member"}
                  </label>
                  <select
                    id={`role-${m.id}`}
                    value={m.role}
                    disabled={busy}
                    onChange={(e) => update(`${base}/members/${m.id}`, "PATCH", { role: e.target.value })}
                    className={`rounded-xl border-2 border-[#13203B]/20 bg-white px-3 py-2 text-[15px] font-bold ${focus}`}
                  >
                    {(Object.keys(roleName) as Role[]).map((r) => (
                      <option key={r} value={r}>
                        {roleName[r]}
                      </option>
                    ))}
                  </select>
                  {!m.you &&
                    (asking === `remove-${m.id}` ? (
                      <Confirm
                        question={`Take ${m.name ?? m.email ?? "this person"} off the team?`}
                        yes="Remove"
                        busy={busy}
                        onYes={() =>
                          run(async () => {
                            await call(`${base}/members/${m.id}`, "DELETE");
                            setD((x) => ({ ...x, members: x.members.filter((y) => y.id !== m.id) }));
                          })
                        }
                        onNo={() => setAsking(null)}
                      />
                    ) : (
                      <button type="button" disabled={busy} onClick={() => setAsking(`remove-${m.id}`)} className={quiet}>
                        Remove&hellip;
                      </button>
                    ))}
                </>
              ) : (
                <span className="text-[15px] font-bold text-[#4A5878]">{roleName[m.role]}</span>
              )}
            </li>
          ))}
        </ul>
        <p className="mt-4 max-w-xl text-[15px] text-[#4A5878]">
          Band and production see the team&rsquo;s sets. Production is for the booth: sound, lights and the livestream.
        </p>
      </section>

      {leader && (
        <section aria-labelledby="sending" className={section}>
          <h2 id="sending" className="text-2xl font-extrabold tracking-tight">
            Who can send sets
          </h2>
          <fieldset className="mt-3" disabled={busy}>
            <legend className="sr-only">Who can send sets to this team</legend>
            {sendChoices.map((c) => (
              <label key={c.value} className="flex cursor-pointer items-start gap-3 py-2">
                <input
                  type="radio"
                  name="sendSets"
                  value={c.value}
                  checked={d.settings.sendSets === c.value}
                  onChange={() => update(base, "PATCH", { settings: { sendSets: c.value } })}
                  className="mt-1.5 size-5 accent-[#13203B]"
                />
                <span>
                  <span className="block text-lg font-bold">{c.label}</span>
                  <span className="block text-[15px] text-[#4A5878]">{c.help}</span>
                </span>
              </label>
            ))}
          </fieldset>
        </section>
      )}

      {leader && d.plan && (
        <section aria-labelledby="plan" className={section}>
          <h2 id="plan" className="text-2xl font-extrabold tracking-tight">
            Plan
          </h2>
          <p className="mt-3 max-w-xl text-lg text-[#33415F]">{planText(d.plan)}</p>
        </section>
      )}

      <section aria-labelledby="done" className={section}>
        <h2 id="done" className="text-2xl font-extrabold tracking-tight">
          {leader ? "Leave or delete" : "Leave the team"}
        </h2>
        {asking === "leave" && me ? (
          <Confirm
            question={d.members.length === 1 ? "You're the only one here, so leaving deletes the team. Leave?" : `Leave ${d.team.name}? You'll need a new invite to come back.`}
            yes="Leave"
            busy={busy}
            onYes={() => leave(`${base}/members/me`, "DELETE")}
            onNo={() => setAsking(null)}
          />
        ) : asking === "delete" ? (
          <Confirm
            question={`Delete ${d.team.name} for everyone on it? This can't be undone.`}
            yes="Delete the team"
            busy={busy}
            onYes={() => leave(base, "DELETE")}
            onNo={() => setAsking(null)}
          />
        ) : (
          <div className="mt-4 flex flex-wrap gap-3">
            <button type="button" disabled={busy} onClick={() => setAsking("leave")} className={outline}>
              Leave the team&hellip;
            </button>
            {leader && (
              <button type="button" disabled={busy} onClick={() => setAsking("delete")} className={`${outline} hover:border-[#B42318] hover:text-[#B42318]`}>
                Delete the team&hellip;
              </button>
            )}
          </div>
        )}
      </section>
    </div>
  );
}

function TeamName({ name, editable, busy, onSave }: { name: string; editable: boolean; busy: boolean; onSave: (name: string) => Promise<boolean> }) {
  const [editing, setEditing] = useState(false);
  const [value, setValue] = useState(name);
  const id = useId();
  if (!editing)
    return (
      <div className="flex flex-wrap items-baseline gap-x-4 gap-y-2">
        <h1 className="text-4xl font-extrabold tracking-tight break-words md:text-5xl">{name}</h1>
        {editable && (
          <button
            type="button"
            onClick={() => {
              setValue(name);
              setEditing(true);
            }}
            className={`text-[15px] font-bold text-[#D9480F] hover:underline ${focus}`}
          >
            Rename
          </button>
        )}
      </div>
    );
  return (
    <form
      onSubmit={async (e) => {
        e.preventDefault();
        if (await onSave(value)) setEditing(false);
      }}
      className="flex flex-wrap items-center gap-3"
    >
      <label htmlFor={id} className="sr-only">
        Team name
      </label>
      <input
        id={id}
        value={value}
        onChange={(e) => setValue(e.target.value)}
        maxLength={80}
        autoFocus
        className={`min-w-0 flex-1 rounded-xl border-2 border-[#13203B]/20 bg-white px-4 py-2 text-2xl font-extrabold ${focus}`}
      />
      <button type="submit" disabled={busy} className={dark}>
        Save
      </button>
      <button type="button" onClick={() => setEditing(false)} className={quiet}>
        Cancel
      </button>
    </form>
  );
}

function InviteLink({ url }: { url: string }) {
  const [copied, setCopied] = useState(false);
  const id = useId();
  return (
    <div className="mt-4 flex flex-wrap items-center gap-3">
      <label htmlFor={id} className="sr-only">
        Invite link
      </label>
      <input
        id={id}
        readOnly
        value={url}
        onFocus={(e) => e.target.select()}
        className={`min-w-0 flex-1 rounded-xl border-2 border-[#13203B]/20 bg-white px-4 py-2.5 font-mono text-[15px] ${focus}`}
      />
      <button
        type="button"
        onClick={async () => {
          await navigator.clipboard.writeText(url).catch(() => {});
          setCopied(true);
          setTimeout(() => setCopied(false), 2000);
        }}
        className={dark}
      >
        {copied ? "Copied" : "Copy link"}
      </button>
      <span aria-live="polite" className="sr-only">
        {copied ? "Link copied" : ""}
      </span>
    </div>
  );
}

function Confirm({ question, yes, busy, onYes, onNo }: { question: string; yes: string; busy: boolean; onYes: () => unknown; onNo: () => void }) {
  const id = useId();
  return (
    <div role="group" aria-labelledby={id} className="mt-4 w-full max-w-xl rounded-2xl border-2 border-[#B42318]/30 bg-white p-5">
      <p id={id} className="text-[17px] font-bold">
        {question}
      </p>
      <div className="mt-4 flex flex-wrap gap-3">
        <button type="button" onClick={onYes} disabled={busy} className={danger}>
          {busy ? "Working…" : yes}
        </button>
        <button type="button" onClick={onNo} disabled={busy} className={quiet}>
          Cancel
        </button>
      </div>
    </div>
  );
}
