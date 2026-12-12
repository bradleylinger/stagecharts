"use client";

import { useState } from "react";
import { call } from "@/components/account/call";
import { focus } from "@/components/site/SiteChrome";

export type SettingDef =
  | { key: string; kind: "switch"; label: string; help: string; default: boolean }
  | { key: string; kind: "choice"; label: string; help: string; default: string; choices: { value: string; label: string }[] };

/** The owner settings, each saved as soon as it's changed. */
export function OwnerSettings({ defs, initial }: { defs: SettingDef[]; initial: Record<string, unknown> }) {
  const [values, setValues] = useState(initial);
  const [saving, setSaving] = useState<string | null>(null);
  const [error, setError] = useState("");
  const [saved, setSaved] = useState("");

  async function save(key: string, value: unknown, label: string) {
    setSaving(key);
    setError("");
    setSaved("");
    try {
      setValues(await call<Record<string, unknown>>("/api/admin/settings", "PATCH", { key, value }));
      setSaved(`Saved: ${label}. It applies everywhere within 15 seconds.`);
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't save. Try again.");
    } finally {
      setSaving(null);
    }
  }

  return (
    <div>
      <p role="status" className="min-h-6 text-[15px] font-bold text-[#2F6B3A]">
        {saved}
      </p>
      {error && (
        <p role="alert" className="rounded-2xl border-2 border-[#B42318]/30 bg-white p-4 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
      <ul className="divide-y divide-[#13203B]/10">
        {defs.map((d) => {
          const v = values[d.key];
          const changed = v !== d.default;
          return (
            <li key={d.key} className="py-4">
              {d.kind === "switch" ? (
                <div className="flex items-start justify-between gap-6">
                  <div>
                    <p id={`l-${d.key}`} className="text-lg font-bold">
                      {d.label}
                      {changed && <span className="ml-2 text-[13px] font-bold text-[#D9480F]">changed from default</span>}
                    </p>
                    <p className="max-w-xl text-[15px] text-[#4A5878]">{d.help}</p>
                  </div>
                  <button
                    type="button"
                    role="switch"
                    aria-checked={v === true}
                    aria-labelledby={`l-${d.key}`}
                    disabled={saving !== null}
                    onClick={() => save(d.key, !v, d.label)}
                    className={`relative mt-1 h-8 w-14 shrink-0 rounded-full transition-colors disabled:opacity-60 ${v ? "bg-[#13203B]" : "bg-[#13203B]/25"} ${focus}`}
                  >
                    <span className={`absolute top-1 size-6 rounded-full bg-white transition-[left] ${v ? "left-7" : "left-1"}`} />
                    <span className="sr-only">{v ? "On" : "Off"}</span>
                  </button>
                </div>
              ) : (
                <fieldset disabled={saving !== null}>
                  <legend className="text-lg font-bold">
                    {d.label}
                    {changed && <span className="ml-2 text-[13px] font-bold text-[#D9480F]">changed from default</span>}
                  </legend>
                  <p className="max-w-xl text-[15px] text-[#4A5878]">{d.help}</p>
                  <div className="mt-2 flex flex-wrap gap-x-6">
                    {d.choices.map((c) => (
                      <label key={c.value} className="flex cursor-pointer items-center gap-2 py-1 text-[17px]">
                        <input
                          type="radio"
                          name={d.key}
                          checked={v === c.value}
                          onChange={() => save(d.key, c.value, d.label)}
                          className="size-5 accent-[#13203B]"
                        />
                        {c.label}
                      </label>
                    ))}
                  </div>
                </fieldset>
              )}
            </li>
          );
        })}
      </ul>
    </div>
  );
}
