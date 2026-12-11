import Link from "next/link";

const directions = [
  { href: "/design/a", name: "A. House lights", about: "A dark stage under a warm spotlight, with charts on white paper. Taken from the app icon." },
  { href: "/design/b", name: "B. The marked-up chart", about: "Light and friendly. The page reads like a chart a worship leader has written notes on." },
  { href: "/design/c", name: "C. Run of show", about: "The production desk view. One song change fires every cue down the line." },
];

export default function Directions() {
  return (
    <main className="mx-auto max-w-2xl px-6 py-20 font-sans">
      <h1 className="text-3xl font-semibold tracking-tight">Home page directions</h1>
      <p className="mt-3 text-zinc-600">Three looks for the same home page. Pick one, or mix parts of them.</p>
      <ul className="mt-10 space-y-6">
        {directions.map((d) => (
          <li key={d.href}>
            <Link href={d.href} className="text-xl font-medium underline underline-offset-4">
              {d.name}
            </Link>
            <p className="mt-1 text-zinc-600">{d.about}</p>
          </li>
        ))}
      </ul>
    </main>
  );
}
