import Link from "next/link";
import { focus } from "@/components/site/SiteChrome";
import { brand } from "@/lib/brand";

/** The slim bar on the band list and set pages: the wordmark (to the set list), a way back, and the account. */
export function BandBar({ back }: { back?: { href: string; label: string } }) {
  return (
    <header className="border-b border-[#13203B]/10 bg-white">
      <div className="mx-auto flex w-full max-w-3xl items-center gap-4 px-5 py-3">
        {back ? (
          <Link href={back.href} className={`min-w-0 truncate text-[15px] font-bold text-[#D9480F] hover:underline ${focus}`}>
            &larr; {back.label}
          </Link>
        ) : (
          <Link href="/band" className={`text-xl font-extrabold tracking-tight ${focus}`}>
            {brand.name}
          </Link>
        )}
        <Link href="/account" className={`ml-auto shrink-0 text-[15px] font-bold text-[#4A5878] hover:text-[#13203B] ${focus}`}>
          Account
        </Link>
      </div>
    </header>
  );
}
