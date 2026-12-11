import { ClerkProvider } from "@clerk/nextjs";
import { SiteFooter, SiteNav } from "@/components/site/SiteChrome";

// Clerk loads only on these pages. The marketing and help pages never include it.
const configured = Boolean(process.env.NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY && process.env.CLERK_SECRET_KEY);

const appearance = {
  variables: {
    colorPrimary: "#D9480F",
    colorForeground: "#13203B",
    colorMutedForeground: "#4A5878",
    colorBackground: "#FFFFFF",
    fontFamily: "var(--font-atkinson), system-ui, sans-serif",
    borderRadius: "0.75rem",
  },
};

export default function AccountLayout({ children }: { children: React.ReactNode }) {
  const page = (
    <div className="flex min-h-full flex-1 flex-col bg-[#F4F6FA] text-[#13203B]">
      <SiteNav />
      <main className="mx-auto w-full max-w-3xl flex-1 px-6 pt-10 pb-24 md:pt-16">{children}</main>
      <SiteFooter />
    </div>
  );
  if (!configured) return page;
  return (
    <ClerkProvider appearance={appearance} signInUrl="/sign-in" afterSignOutUrl="/">
      {page}
    </ClerkProvider>
  );
}
