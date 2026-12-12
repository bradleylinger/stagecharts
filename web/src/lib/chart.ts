import "server-only";
import sanitize from "sanitize-html";

// Charts arrive as HTML drawn by the leader's app (ChordProKit's ChordProHTML.fragment). They come from a device,
// not from the site's own code, so only the handful of tags and classes that renderer makes are kept. Anything
// else, scripts, links, styles, event handlers and other attributes, is dropped.

const classes = {
  div: ["by", "meta", "l", "c", "note", "gap"],
  section: ["chorus"],
  span: ["w"],
};

export function cleanChart(html: string): string {
  return sanitize(html, {
    allowedTags: ["h1", "h2", "h3", "div", "section", "span", "b", "i"],
    allowedAttributes: { div: ["class"], section: ["class", "data-s"], span: ["class"] },
    allowedClasses: classes,
    disallowedTagsMode: "discard",
    // <section id="s3"> marks where a sticky note goes. It becomes data-s="3" so it can't clash with the page's IDs.
    transformTags: {
      section: (tag, attribs) => {
        const n = /^s(\d{1,4})$/.exec(attribs.id ?? "")?.[1];
        const out: Record<string, string> = {};
        if (attribs.class) out.class = attribs.class;
        if (n) out["data-s"] = n;
        return { tagName: tag, attribs: out };
      },
    },
  }).trim();
}

/** Plain text from a device: control characters out, length capped. */
export function cleanText(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  const s = v.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").trim();
  return s ? s.slice(0, max) : null;
}
