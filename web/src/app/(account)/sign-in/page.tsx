import type { Metadata } from "next";
import { SignIn } from "@clerk/nextjs";
import { NotOpen } from "@/components/account/NotOpen";
import { brand } from "@/lib/brand";

export const metadata: Metadata = { title: "Sign in" };

const configured = Boolean(process.env.NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY && process.env.CLERK_SECRET_KEY);

export default function SignInPage() {
  if (!configured) return <NotOpen />;
  return (
    <div className="flex flex-col items-center">
      <h1 className="sr-only">Sign in to {brand.name}</h1>
      <SignIn routing="hash" withSignUp fallbackRedirectUrl="/account" signUpFallbackRedirectUrl="/account" />
    </div>
  );
}
