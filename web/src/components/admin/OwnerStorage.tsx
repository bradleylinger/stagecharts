"use client";

import { useState } from "react";
import { call } from "@/components/account/call";
import { focus } from "@/components/site/SiteChrome";
import type { StorageReport } from "@/lib/storage";

const size = (b: number) => (b >= 1e9 ? `${(b / 1e9).toFixed(1)} GB` : b >= 1e6 ? `${(b / 1e6).toFixed(1)} MB` : `${Math.round(b / 1e3)} KB`);
const files = (n: number) => `${n} ${n === 1 ? "file" : "files"}`;

/** What's in file storage, and a button to clear out what nothing uses. */
export function OwnerStorage({ initial }: { initial: StorageReport }) {
  const [r, setR] = useState(initial);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState("");
  const [error, setError] = useState("");
  if (!r.configured) return <p className="mt-2 text-[17px] text-[#33415F]">No Blob store is connected.</p>;
  const removable = r.unused.count + r.abandoned.count;

  async function clear() {
    setBusy(true);
    setError("");
    setDone("");
    try {
      const out = await call<{ files: number; uploads: number; bytes: number; report: StorageReport }>("/api/admin/storage", "POST");
      setR(out.report);
      setDone(`Removed ${files(out.files)} and ${out.uploads} unfinished ${out.uploads === 1 ? "upload" : "uploads"}, ${size(out.bytes)}.`);
    } catch (e) {
      setError(e instanceof Error ? e.message : "Couldn't clear storage. Try again.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div>
      <ul className="mt-2 divide-y divide-[#13203B]/10 text-lg">
        <li className="py-2">PDF charts: {files(r.pdfs.count)}, {size(r.pdfs.bytes)}</li>
        <li className="py-2">Practice tracks: {files(r.tracks.count)}, {size(r.tracks.bytes)}</li>
        <li className="py-2">
          Not used by any sent set for a week: {files(r.unused.count)}, {size(r.unused.bytes)}
        </li>
        <li className="py-2">
          Uploads never finished: {r.abandoned.count}, {size(r.abandoned.bytes)}
        </li>
      </ul>
      <button
        type="button"
        onClick={clear}
        disabled={busy || removable === 0}
        className={`mt-3 rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] disabled:opacity-50 ${focus}`}
      >
        {busy ? "Removing…" : "Remove unused files"}
      </button>
      <p className="mt-2 max-w-xl text-[14px] text-[#4A5878]">
        Removes only files no sent set lists, a week after they arrived, and uploads that never finished. If a leader sends a set
        that needs one again, the app uploads it again.
      </p>
      <p role="status" className="mt-2 min-h-6 text-[15px] font-bold text-[#2F6B3A]">
        {done}
      </p>
      {error && (
        <p role="alert" className="rounded-2xl border-2 border-[#B42318]/30 bg-white p-4 text-[15px] font-bold text-[#B42318]">
          {error}
        </p>
      )}
    </div>
  );
}
