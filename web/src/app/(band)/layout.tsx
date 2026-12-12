// The band pages: a set and its charts, read on a phone at rehearsal or a laptop at home. No marketing nav; each
// page has its own slim bar.

export default function BandLayout({ children }: { children: React.ReactNode }) {
  return <div className="flex min-h-full flex-1 flex-col bg-[#F4F6FA] text-[#13203B]">{children}</div>;
}
