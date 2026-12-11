import type { HelpBlock } from "@/lib/help";

/** Help text uses **bold** for the names of buttons and menus. */
export function Inline({ text }: { text: string }) {
  const parts = text.split("**");
  return (
    <>
      {parts.map((p, i) =>
        i % 2 === 1 ? (
          <strong key={i} className="font-bold text-[#13203B]">{p}</strong>
        ) : (
          <span key={i}>{p}</span>
        ),
      )}
    </>
  );
}

export function HelpBody({ blocks }: { blocks: HelpBlock[] }) {
  return (
    <div className="space-y-5 text-[18px] leading-relaxed text-[#33415F]">
      {blocks.map((b, i) => {
        if (b.type === "p") return <p key={i}><Inline text={b.text} /></p>;
        const List = b.type === "ol" ? "ol" : "ul";
        return (
          <List key={i} className={`space-y-2.5 pl-6 ${b.type === "ol" ? "list-decimal marker:font-bold marker:text-[#13203B]" : "list-disc marker:text-[#D9480F]"}`}>
            {b.items.map((item, j) => (
              <li key={j} className="pl-1.5">
                <Inline text={item.text} />
                {item.children && (
                  <ul className="mt-2 list-disc space-y-2 pl-6 marker:text-[#6B7896]">
                    {item.children.map((c, k) => (
                      <li key={k} className="pl-1"><Inline text={c} /></li>
                    ))}
                  </ul>
                )}
              </li>
            ))}
          </List>
        );
      })}
    </div>
  );
}
