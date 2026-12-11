import type { Metadata } from "next";

// Design explorations: never indexed, never linked from the real site.
export const metadata: Metadata = {
  title: "Design directions",
  robots: { index: false, follow: false },
};

export default function DesignLayout({ children }: LayoutProps<"/design">) {
  return children;
}
