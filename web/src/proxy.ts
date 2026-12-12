import { clerkMiddleware } from "@clerk/nextjs/server";
import { NextResponse } from "next/server";

// Clerk runs only where someone can be signed in: the account pages and the account API. Marketing and help pages
// stay static and never load it. Until the Clerk keys are set, those routes answer "not open yet" by themselves.
const configured = Boolean(process.env.NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY && process.env.CLERK_SECRET_KEY);

export default configured ? clerkMiddleware() : () => NextResponse.next();

export const config = {
  matcher: ["/account/:path*", "/sign-in/:path*", "/join/:path*", "/band/:path*", "/api/v1/me/:path*", "/api/v1/teams/:path*", "/api/v1/join/:path*", "/api/v1/files/:path*", "/api/v1/purchases/:path*", "/admin/:path*", "/api/admin/:path*"],
};
