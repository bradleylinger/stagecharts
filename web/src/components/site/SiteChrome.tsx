import Link from "next/link";
import { brand } from "@/lib/brand";

export const focus = "focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#D9480F]";

const links = [
  { href: "/#leaders", label: "Leaders" },
  { href: "/#band", label: "The band" },
  { href: "/#booth", label: "The booth" },
  { href: "/features", label: "Features" },
  { href: "/#pricing", label: "Pricing" },
  { href: "/help", label: "Help" },
];

export function SiteNav({ current }: { current?: string }) {
  return (
    <nav className="mx-auto flex w-full max-w-6xl items-center justify-between gap-4 px-6 py-6" aria-label="Main">
      <Link href="/" className={`text-2xl font-extrabold tracking-tight ${focus}`}>
        {brand.name}
      </Link>
      <ul className="hidden gap-8 text-[15px] text-[#4A5878] md:flex">
        {links.map((l) => (
          <li key={l.href}>
            <Link
              href={l.href}
              aria-current={current === l.href ? "page" : undefined}
              className={`hover:text-[#13203B] aria-[current=page]:font-bold aria-[current=page]:text-[#13203B] ${focus}`}
            >
              {l.label}
            </Link>
          </li>
        ))}
      </ul>
      <a href={brand.testFlightURL} className={`rounded-full bg-[#13203B] px-5 py-2.5 text-[15px] font-bold text-white hover:bg-[#1f2f52] ${focus}`}>
        Join the beta
      </a>
    </nav>
  );
}

export function SiteFooter() {
  return (
    <footer className="border-t border-[#13203B]/10">
      <div className="mx-auto flex max-w-6xl flex-wrap justify-between gap-4 px-6 py-8 text-[15px] text-[#6B7896]">
        <span>{brand.name}, the service assistant for worship teams and the people behind them.</span>
        <span className="flex gap-6">
          <Link href="/features" className="hover:text-[#13203B]">Features</Link>
          <Link href="/help" className="hover:text-[#13203B]">Help</Link>
          <Link href="/account" className="hover:text-[#13203B]">Account</Link>
          <a href={`mailto:${brand.supportEmail}`} className="hover:text-[#13203B]">Contact</a>
        </span>
      </div>
    </footer>
  );
}
