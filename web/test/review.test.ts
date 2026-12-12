import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { gzipSync } from "node:zlib";
import { deleteAccount } from "@/lib/account";
import { largeBody } from "@/lib/api";
import * as S from "@/lib/sets";
import * as T from "@/lib/teams";
import { people } from "./helpers";

// Fixes from the security review of 2026-12-12.

const fixture = JSON.parse(readFileSync(path.join(__dirname, "fixtures/set.json"), "utf8"));
const setId: string = fixture.set.id;

test("a hostile ChordPro title can't stall the server", () => {
  const evil = structuredClone(fixture);
  delete evil.web.items[0].title;
  evil.songs[0].chordPro = "{t:a" + " ".repeat(1_000_000);
  const started = Date.now();
  S.readSentSet(setId, evil);
  assert.ok(Date.now() - started < 1000, `took ${Date.now() - started} ms`);
  const plain = structuredClone(fixture);
  delete plain.web.items[0].title;
  assert.equal((S.readSentSet(setId, plain).chart.items[0] as { title: string }).title, "Amazing Grace");
});

test("repeated items are kept once, and a set's charts have a size limit", () => {
  const dup = structuredClone(fixture);
  dup.set.items = Array.from({ length: 150 }, () => fixture.set.items[0]);
  assert.equal(S.readSentSet(setId, dup).chart.items.length, 1);

  const big = structuredClone(fixture);
  const chart = "<div class=\"l\">" + "x".repeat(290_000) + "</div>";
  big.set.items = Array.from({ length: 10 }, (_, i) => ({ id: `00000000-0000-0000-0000-${String(i).padStart(12, "0")}`, songID: "Amazing Grace.cho" }));
  big.web.items = big.set.items.map((it: { id: string }) => ({ id: it.id, chords: Array(8).fill(chart) }));
  assert.throws(() => S.readSentSet(setId, big), { status: 413 });
});

test("a compressed body that unpacks too big is refused without unpacking it all", async () => {
  const bomb = gzipSync(Buffer.alloc(60_000_000));
  const r = await largeBody(new Request("http://x/", { method: "PUT", headers: { "content-encoding": "gzip" }, body: new Uint8Array(bomb) }));
  assert.ok(r instanceof Response && r.status === 413);
});

test("two leaders stepping down at once leave the team with a leader", async () => {
  await people("a", "b", "c");
  const team = (await T.createTeam("a", "Race")).team.id;
  const code = (await T.teamDetail(team, "a")).invite!.code;
  await T.joinTeam(code, "b");
  await T.setRole(team, "a", "b", "leader");
  await Promise.allSettled([T.setRole(team, "a", "a", "band"), T.setRole(team, "b", "b", "band")]);
  const d = await T.teamDetail(team, "a").catch(() => T.teamDetail(team, "b"));
  assert.ok(d.members.some((m) => m.role === "leader"), "still has a leader");

  await T.joinTeam(code, "c");
  const leaders = d.members.filter((m) => m.role === "leader").map((m) => m.id);
  if (leaders.length === 1) await T.setRole(team, leaders[0], leaders[0] === "a" ? "b" : "a", "leader");
  await Promise.allSettled([T.removeMember(team, "a", "a"), T.removeMember(team, "b", "b")]);
  const after = await T.teamDetail(team, "c");
  assert.ok(after.members.some((m) => m.role === "leader"), "still has a leader after both try to leave");
});

test("co-leaders deleting their accounts at once never leave a team locked", async () => {
  await people("x", "y", "z");
  const team = (await T.createTeam("x", "Both leave")).team.id;
  const code = (await T.teamDetail(team, "x")).invite!.code;
  await T.joinTeam(code, "y");
  await T.joinTeam(code, "z");
  await T.setRole(team, "x", "y", "leader");
  await Promise.all([deleteAccount("x"), deleteAccount("y")]);
  const left = await T.teamDetail(team, "z").catch(() => null);
  assert.ok(left === null || left.team.role === "leader", "the team is gone, or its remaining member now leads it");
});

test("two taps on Invite band make one team", async () => {
  await people("tapper");
  const [one, two] = await Promise.all([T.ownTeam("tapper"), T.ownTeam("tapper")]);
  assert.equal(one.detail.team.id, two.detail.team.id);
  assert.equal((await T.teamsOf("tapper")).length, 1);
});
