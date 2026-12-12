import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { bandView, updateBandView } from "@/lib/bandview";
import { cleanChart } from "@/lib/chart";
import { withNotes } from "@/lib/chart-notes";
import * as S from "@/lib/sets";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

// A band copy made by the app's own renderer (ChordProKit), with two public-domain hymns, a moment and a PDF song.
const fixture = JSON.parse(readFileSync(path.join(__dirname, "fixtures/set.json"), "utf8"));
const setId: string = fixture.set.id;
const sent = () => structuredClone(fixture);
type Song = Extract<S.BandItem, { kind: "song" }>;

test("reading what the app sends", () => {
  const r = S.readSentSet(setId, sent());
  assert.equal(r.name, "Sunday morning");
  assert.equal(r.day, "2026-12-13");
  assert.deepEqual(r.chart.items.map((i) => i.kind), ["song", "moment", "song", "song"]);
  const grace = r.chart.items[0] as Song;
  assert.equal(grace.title, "Amazing Grace");
  assert.equal(grace.key, "A");
  assert.equal(grace.tempo, 72);
  assert.equal(grace.chords.length, 8);
  assert.ok(grace.words);
  assert.match(grace.chords[2], /capo 2: G shapes/);
  assert.deepEqual(grace.notes.map((n) => n.section), [0, null]);
  const pdf = r.chart.items[3] as Song;
  assert.equal(pdf.pdf?.sha256, "ab".repeat(32));
  assert.equal(pdf.chords.length, 0);

  const undated = sent();
  delete undated.web.day;
  undated.set.undated = true;
  assert.equal(S.readSentSet(setId, undated).day, null);
});

test("cleaning keeps the app's chart and drops everything else", () => {
  const raw: string = fixture.web.items[0].chords[0];
  const norm = (h: string) =>
    h
      .replace(/&#39;/g, "'")
      .replace(/\s+/g, " ")
      .replace(/ id="s(\d+)"/g, ' data-s="$1"')
      .replace(/ class="chorus" data-s="(\d+)"/g, ' data-s="$1" class="chorus"')
      .trim();
  assert.equal(norm(cleanChart(raw)), norm(raw));

  const evil = sent();
  evil.web.items[0].chords[0] =
    `<h1 onclick="x()">Hi</h1><script>alert(1)</script><img src=x onerror=alert(1)><a href="javascript:x">l</a>` +
    `<div class="l evil" style="color:red">t</div><section id="s1" onmouseover="x"><iframe src="//evil"></iframe></section>`;
  evil.set.items[0].helixSnapshot = 3;
  evil.set.planningCenter = { planID: "secret" };
  evil.songs[0].pdfData = "AAAA";
  const r = S.readSentSet(setId, evil);
  const h = (r.chart.items[0] as Song).chords[0];
  assert.doesNotMatch(h, /script|onerror|onclick|onmouseover|iframe|img|javascript|style|evil/);
  assert.match(h, /<div class="l">t<\/div>/);
  assert.match(h, /data-s="1"/);
  assert.doesNotMatch(JSON.stringify(r.source), /helix|secret|pdfData|AAAA|speakers/i);

  const noted = withNotes('<h1>x</h1><section data-s="0">\n<h2>V</h2>', [{ section: 0, text: "<b>$1 & $&</b>", tint: "pink" }]);
  assert.match(noted, /&lt;b&gt;\$1 &amp; \$&amp;&lt;\/b&gt;/);
});

test("refusing what can't be shown", () => {
  assert.throws(() => S.readSentSet("00000000-0000-0000-0000-000000000000", sent()), { status: 400 });
  assert.throws(() => S.readSentSet(setId, { ...sent(), format: 2 }), { status: 400 });
  const noSongs = sent();
  noSongs.set.items = [fixture.set.items[1]];
  assert.throws(() => S.readSentSet(setId, noSongs), { status: 400 });
});

test("sending, reading and access", async () => {
  await people("lead", "band", "outsider");
  const team = (await T.ownTeam("lead")).detail;
  await T.joinTeam(team.invite!.code, "band");
  const id = team.team.id;

  await refused(S.putSet(id, setId, "band", sent()), 403);
  await refused(S.putSet(id, setId, "outsider", sent()), 404);
  const summary = await S.putSet(id, setId.toUpperCase(), "lead", sent());
  assert.equal(summary.songCount, 3);
  assert.ok(summary.url.endsWith(`/band/${id}/${setId.toLowerCase()}`));

  const again = sent();
  again.set.name = "Sunday AM (v2)";
  await S.putSet(id, setId, "lead", again);
  assert.equal((await S.teamSets(id, "band")).length, 1, "sending again replaces the set");
  const read = await S.bandSet(id, setId, "band");
  assert.equal(read.name, "Sunday AM (v2)");
  assert.equal(read.role, "band");
  assert.equal(read.sentBy, "Pat Leader");
  await refused(S.bandSet(id, setId, "outsider"), 404);
  assert.equal((await S.bandSets("band")).length, 1);
  assert.equal((await S.bandSets("outsider")).length, 0);

  assert.ok(await S.setHasFile(id, setId, "band", "ab".repeat(32)));
  assert.ok(!(await S.setHasFile(id, setId, "band", "cd".repeat(32))));
  assert.deepEqual(await S.missingFiles(["ab".repeat(32), "nothex"]), ["ab".repeat(32)]);

  await refused(S.deleteSet(id, setId, "band"), 403);
  await S.deleteSet(id, setId, "lead");
  assert.equal((await S.teamSets(id, "lead")).length, 0);

  await S.putSet(id, setId, "lead", sent());
  await T.removeMember(id, "lead", "band");
  await refused(S.bandSet(id, setId, "band"), 404);
});

test("chart settings follow the person", async () => {
  await people("reader");
  assert.equal((await bandView("reader")).size, 20);
  let v = await updateBandView("reader", { size: 26, dark: true, capo: { "Amazing Grace.cho": 2 } });
  assert.deepEqual(v, { size: 26, dark: true, chords: true, capo: { "Amazing Grace.cho": 2 } });
  v = await updateBandView("reader", { size: 999, capo: { "Amazing Grace.cho": 0, x: 9 } });
  assert.deepEqual(v, { size: 20, dark: true, chords: true, capo: {} });
});
