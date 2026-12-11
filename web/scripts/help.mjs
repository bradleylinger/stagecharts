// Turns the app's Help (App/Resources/Help.md) into src/generated/help.json for /help.
// Runs before `next dev` and `next build`, so the site's help always matches the app's.
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const web = join(dirname(fileURLToPath(import.meta.url)), "..");
const source = join(web, "..", "App", "Resources", "Help.md");
const out = join(web, "src", "generated", "help.json");

export const slugify = (s) =>
  s.toLowerCase().replace(/[’']/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");

function parse(md) {
  const articles = [];
  let a = null;
  let block = null; // the paragraph or list being built
  const close = () => { block = null; };
  for (const raw of md.split("\n")) {
    const line = raw.replace(/\s+$/, "");
    if (line.startsWith("# ")) continue;
    if (line.startsWith("## ")) {
      const title = line.slice(3).trim();
      a = { slug: slugify(title), title, keywords: [], blocks: [] };
      articles.push(a);
      close();
      continue;
    }
    if (!a) continue;
    if (line.startsWith("Keywords:")) {
      a.keywords = line.slice(9).split(",").map((k) => k.trim()).filter(Boolean);
      continue;
    }
    if (line === "") { close(); continue; }
    const nested = line.match(/^\s{2,}(?:-|\d+\.)\s+(.*)$/);
    const bullet = line.match(/^-\s+(.*)$/);
    const numbered = line.match(/^\d+\.\s+(.*)$/);
    if (nested && block && block.type !== "p" && block.items.length) {
      const last = block.items[block.items.length - 1];
      (last.children ??= []).push(nested[1]);
    } else if (bullet || numbered) {
      const type = bullet ? "ul" : "ol";
      if (!block || block.type !== type) { block = { type, items: [] }; a.blocks.push(block); }
      block.items.push({ text: (bullet ?? numbered)[1] });
    } else if (block && block.type === "p") {
      block.text += " " + line.trim();
    } else {
      block = { type: "p", text: line.trim() };
      a.blocks.push(block);
    }
  }
  return articles;
}

const articles = parse(readFileSync(source, "utf8"));
const seen = new Set();
for (const a of articles) {
  if (seen.has(a.slug)) throw new Error(`Two help articles share the address /help/${a.slug}`);
  seen.add(a.slug);
}
mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, JSON.stringify(articles, null, 1) + "\n");
console.log(`help: ${articles.length} articles from App/Resources/Help.md`);
