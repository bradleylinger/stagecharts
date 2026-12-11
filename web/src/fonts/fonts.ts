// Self-hosted fonts (SIL Open Font License, Latin subset from Google Fonts), so builds never depend on a
// network fetch and visitors' browsers never call Google.
import localFont from "next/font/local";

export const geist = localFont({ src: "./geist-100-900.woff2", weight: "100 900", variable: "--font-geist-sans" });
export const geistMono = localFont({ src: "./geist-mono-100-900.woff2", weight: "100 900", variable: "--font-geist-mono" });

// Archivo carries a width axis (62–125%), so one family gives both the wide headlines and the body.
export const archivo = localFont({
  src: "./archivo-100-900.woff2",
  weight: "100 900",
  variable: "--font-archivo",
  declarations: [{ prop: "font-stretch", value: "62% 125%" }],
});

export const atkinson = localFont({ src: "./atkinson-next-200-800.woff2", weight: "200 800", variable: "--font-atkinson" });

export const barlow = localFont({
  src: [
    { path: "./barlow-400.woff2", weight: "400" },
    { path: "./barlow-500.woff2", weight: "500" },
    { path: "./barlow-600.woff2", weight: "600" },
  ],
  variable: "--font-barlow",
});

export const barlowCondensed = localFont({
  src: [
    { path: "./barlow-condensed-500.woff2", weight: "500" },
    { path: "./barlow-condensed-600.woff2", weight: "600" },
    { path: "./barlow-condensed-700.woff2", weight: "700" },
  ],
  variable: "--font-barlow-condensed",
});
