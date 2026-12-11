import type { Metadata } from "next";
import { atkinson, geist as geistSans, geistMono } from "@/fonts/fonts";
import { brand } from "@/lib/brand";
import "./globals.css";

export const metadata: Metadata = {
  title: { default: `${brand.name}: ${brand.tagline}`, template: `%s | ${brand.name}` },
  description:
    "Chord charts and set lists for worship teams. When you move to the next song, the click, pads, guitar presets, mixer, lyrics and cameras move with you. For iPad, iPhone and Mac.",
  // Pre-launch: keep search engines out until the name and domain are final. Remove at launch.
  robots: { index: false, follow: false },
};

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html
      lang="en"
      className={`${atkinson.variable} ${geistSans.variable} ${geistMono.variable} h-full antialiased`}
    >
      <body className="min-h-full flex flex-col">{children}</body>
    </html>
  );
}
