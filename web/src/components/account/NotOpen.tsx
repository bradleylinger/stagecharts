import Link from "next/link";
import { focus } from "@/components/site/SiteChrome";
import { brand } from "@/lib/brand";

export function NotOpen() {
  return (
    <div>
      <h1 className="text-4xl font-extrabold tracking-tight md:text-5xl">Accounts aren&rsquo;t open yet.</h1>
      <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#33415F]">
        You don&rsquo;t need one: everything in {brand.name} works without signing in. Accounts will let you send sets to your
        band&rsquo;s phones and browsers.
      </p>
      <p className="mt-8">
        <Link href="/" className={`font-bold underline decoration-[#D9480F] decoration-2 underline-offset-4 ${focus}`}>
          Back to the home page
        </Link>
      </p>
    </div>
  );
}
