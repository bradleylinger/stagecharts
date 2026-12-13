import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { account } from "@/lib/account";
import { betaEndsAt, endGrant, grantPlan, planFor, planList, recordEntitlement, teamCanReceive, teamPlanStatus, updateEntitlement } from "@/lib/plans";
import * as S from "@/lib/sets";
import { setOwnerSetting } from "@/lib/settings";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

const fixture = JSON.parse(readFileSync(path.join(__dirname, "fixtures/set.json"), "utf8"));
const setId: string = fixture.set.id;
const sent = () => structuredClone(fixture);
const later = (days: number) => new Date(Date.now() + days * 86_400_000);

test("the beta gives everyone Leader; without it, Band until a purchase", async () => {
  await people("p1");
  assert.deepEqual(await planFor("p1"), { name: "leader", source: "beta", until: "2027-02-01T05:59:59.999Z", includes: ["planning", "production"] });

  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  assert.deepEqual(await planFor("p1"), { name: "band", source: "free", includes: [] });
  await refused(T.createTeam("p1", "Band"), 402);

  await recordEntitlement({ userId: "p1", plan: "leader", source: "stripe", externalId: "sub_1", status: "active", endsAt: later(30), renews: true });
  const p = await planFor("p1");
  assert.equal(p.name, "leader");
  assert.equal(p.source, "stripe");
  assert.equal(p.tier, "leader");
  assert.deepEqual(p.includes, ["planning"]);
  assert.equal((await account("p1")).plan.source, "stripe");

  // Payment being retried still counts; cancelled runs to its end; ended, refunded or expired doesn't.
  await updateEntitlement("sub_1", { status: "past_due" });
  assert.equal((await planFor("p1")).name, "leader");
  await updateEntitlement("sub_1", { status: "canceled", renews: false });
  assert.equal((await planFor("p1")).name, "band");
  await updateEntitlement("sub_1", { status: "active", endsAt: later(-1) });
  assert.equal((await planFor("p1")).name, "band");

  // A renewal updates the same row.
  await recordEntitlement({ userId: "p1", plan: "leader", source: "stripe", externalId: "sub_1", status: "active", endsAt: later(365), renews: true });
  assert.equal((await planFor("p1")).name, "leader");
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("a grant with no end, and Church beats Leader", async () => {
  await people("p2");
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  await recordEntitlement({ userId: "p2", plan: "leader", source: "grant", externalId: "grant:p2:1", status: "active", endsAt: null, renews: false });
  assert.equal((await planFor("p2")).until, null);
  await recordEntitlement({ userId: "p2", plan: "church", source: "apple", externalId: "apple:1", status: "active", endsAt: later(30), renews: true });
  const p = await planFor("p2");
  assert.equal(p.tier, "church");
  assert.deepEqual(p.includes, ["planning", "production"]);
  await assert.rejects(recordEntitlement({ plan: "leader", source: "grant", externalId: "x", status: "active", endsAt: null, renews: false }));
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("a Church team plan covers the team's first three leaders and lets the team receive sets", async () => {
  await people("c1", "c2", "c3", "c4", "cband");
  const team = await T.createTeam("c1", "Church"); // made during the beta
  const id = team.team.id;
  for (const p of ["c2", "c3", "c4", "cband"]) await T.joinTeam(team.invite!.code, p);
  for (const p of ["c2", "c3", "c4"]) await T.setRole(id, "c1", p, "leader");

  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  assert.equal(await teamCanReceive(id), false);
  await refused(S.putSet(id, setId, "c1", sent()), 402);

  await recordEntitlement({ teamId: id, plan: "church", source: "stripe", externalId: "sub_church", status: "active", endsAt: later(30), renews: true });
  assert.equal(await teamCanReceive(id), true);
  for (const p of ["c1", "c2", "c3"]) {
    const plan = await planFor(p);
    assert.equal(plan.source, "team", p);
    assert.equal(plan.team?.id, id);
  }
  assert.equal((await planFor("c4")).name, "band"); // the fourth leader needs their own plan
  assert.equal((await planFor("cband")).name, "band"); // band is always free, and needs nothing
  await people("cdesk");
  await T.joinTeam(team.invite!.code, "cdesk");
  await T.setRole(id, "c1", "cdesk", "production");
  const desk = await planFor("cdesk"); // the production desk gets the booth's tools
  assert.deepEqual([desk.name, desk.source, desk.includes], ["band", "team", ["production"]]);
  // The production desk is the first two production members, unless the owners change it; leaders' seats too.
  await people("cdesk2", "cdesk3");
  for (const p of ["cdesk2", "cdesk3"]) {
    await T.joinTeam(team.invite!.code, p);
    await T.setRole(id, "c1", p, "production");
  }
  assert.deepEqual((await planFor("cdesk2")).includes, ["production"]);
  assert.deepEqual((await planFor("cdesk3")).includes, []);
  await setOwnerSetting("churchProductionSeats", 3, "owner");
  assert.deepEqual((await planFor("cdesk3")).includes, ["production"]);
  await setOwnerSetting("churchProductionSeats", 0, "owner");
  assert.deepEqual((await planFor("cdesk")).includes, []);
  await setOwnerSetting("churchProductionSeats", 2, "owner");
  await setOwnerSetting("churchLeaderSeats", 4, "owner");
  assert.equal((await planFor("c4")).source, "team");
  assert.deepEqual((await teamPlanStatus(id)).seats, { leaders: 4, production: 2 });
  await setOwnerSetting("churchLeaderSeats", 3, "owner");
  await assert.rejects(setOwnerSetting("churchLeaderSeats", 0, "owner"));
  await assert.rejects(setOwnerSetting("churchProductionSeats", 2.5, "owner"));
  await S.putSet(id, setId, "c4", sent()); // but any leader can send, because the team has a plan
  assert.ok(await S.bandSet(id, setId, "cband"));

  // Sets already sent stay readable after the plan lapses; only sending pauses.
  await updateEntitlement("sub_church", { status: "canceled" });
  await refused(S.putSet(id, setId, "c1", sent()), 402);
  assert.ok(await S.bandSet(id, setId, "cband"));
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("practice tracks in the band copy", async () => {
  const raw = sent();
  const a = "1".repeat(64);
  const b = "2".repeat(64);
  raw.web.items[0].tracks = [
    { label: "Alto", kind: "part", sha256: b, size: 4_800_000, type: "audio/mp4", durationSeconds: 301.23, keyShift: 2 },
    { label: "Recording", kind: "recording", sha256: a, size: 9_000_000, type: "audio/mpeg", durationSeconds: 301.2, keyShift: 0 },
    { label: "Bad type", kind: "part", sha256: "3".repeat(64), size: 10, type: "text/html" },
    { label: "Bad hash", kind: "part", sha256: "zz", size: 10, type: "audio/mp4" },
    { label: "Again", kind: "part", sha256: b, size: 10, type: "audio/mp4" },
    { label: "Way off", kind: "part", sha256: "4".repeat(64), size: 10, type: "AUDIO/MP4", keyShift: 99 },
  ];
  const song = S.readSentSet(setId, raw).chart.items[0] as Extract<S.BandItem, { kind: "song" }>;
  assert.deepEqual(
    song.tracks?.map((t) => [t.label, t.kind, t.type, t.keyShift]),
    [
      ["Recording", "recording", "audio/mpeg", 0],
      ["Alto", "part", "audio/mp4", 2],
      ["Way off", "part", "audio/mp4", 0],
    ],
  );
  assert.equal(song.tracks?.[1].durationSeconds, 301.2);
  // Songs without tracks don't carry an empty list.
  assert.equal("tracks" in (S.readSentSet(setId, sent()).chart.items[0] as object), false);

  await people("t1", "tband", "toutsider");
  const team = await T.createTeam("t1", "Tracks");
  await T.joinTeam(team.invite!.code, "tband");
  await S.putSet(team.team.id, setId, "t1", raw);
  assert.equal(await S.setHasFile(team.team.id, setId, "tband", a), true);
  assert.equal(await S.setHasFile(team.team.id, setId, "tband", "5".repeat(64)), false);
  await refused(S.setHasFile(team.team.id, setId, "toutsider", a), 404);
});

test("owners give plans to people and teams, and can end only grants", async () => {
  await people("g1", "g2");
  const team = await T.createTeam("g2", "Granted");
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");

  const id = await grantPlan({ who: "G1@Example.com", plan: "leader", months: 3, by: "owner", note: "beta tester" });
  const p = await planFor("g1");
  assert.equal(p.source, "grant");
  assert.ok(p.until && new Date(p.until) > new Date(Date.now() + 80 * 86_400_000));

  await grantPlan({ who: team.team.id, plan: "church", months: null, by: "owner" });
  assert.equal((await planFor("g2")).source, "team");
  await assert.rejects(grantPlan({ who: team.team.id, plan: "leader", months: 1, by: "owner" }), /Church team/);
  await assert.rejects(grantPlan({ who: "nobody@example.com", plan: "leader", months: 1, by: "owner" }), /signed in/);
  await assert.rejects(grantPlan({ who: "g1", plan: "leader", months: 0, by: "owner" }), /Months/);

  const rows = await planList();
  assert.ok(rows.some((r) => r.externalId === id && r.userEmail === "g1@example.com"));
  assert.ok(rows.some((r) => r.teamName === "Granted"));

  await endGrant(id);
  assert.equal((await planFor("g1")).name, "band");
  await assert.rejects(endGrant("sub_1"), /isn't a grant/);
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("band members get the sent set back as the app imports it", async () => {
  await people("bl", "bb", "bx");
  const team = await T.createTeam("bl", "Bundle");
  await T.joinTeam(team.invite!.code, "bb");
  const raw = sent();
  raw.songs[0].partShifts = { Alto: 3, Tenor: 0, "": 2, Bass: 99 };
  await S.putSet(team.team.id, setId, "bl", raw);
  const b = await S.setBundle(team.team.id, setId.toUpperCase(), "bb");
  assert.equal(b.format, 1);
  assert.equal(b.teamId, team.team.id);
  assert.equal((b.set as { name: string }).name, "Sunday morning");
  assert.equal(b.songs.length, fixture.songs.length);
  const first = b.songs.find((s) => s.fileName === fixture.songs[0].fileName)!;
  assert.ok(first.chordPro.length > 0);
  assert.deepEqual(first.partShifts, { Alto: 3 });
  assert.ok(first.notes && first.notes.length > 0);
  assert.ok(b.songs.some((s) => s.pdf?.sha256 === "ab".repeat(32)));
  assert.equal(JSON.stringify(b).includes("<"), false, "no drawn HTML in the bundle");
  await refused(S.setBundle(team.team.id, setId, "bx"), 404);
});

test("storage cleanup only ever picks files no sent set lists, after a week", async () => {
  const { unusedFiles } = await import("@/lib/storage");
  const { db } = await import("@/db");
  const { files } = await import("@/db/schema");
  await people("sl");
  const team = await T.createTeam("sl", "Storage");
  const raw = sent();
  const listed = "6".repeat(64);
  raw.web.items[0].tracks = [{ label: "Recording", kind: "recording", sha256: listed, size: 10, type: "audio/mp4" }];
  await S.putSet(team.team.id, setId, "sl", raw);
  const weekAgo = new Date(Date.now() - 8 * 86_400_000);
  const d = await db();
  await d.insert(files).values([
    { sha256: listed, size: 10, type: "audio/mp4", createdAt: weekAgo },
    { sha256: "7".repeat(64), size: 20, type: "audio/mp4", createdAt: weekAgo },
    { sha256: "8".repeat(64), size: 30, type: "audio/mp4" }, // new: kept, its set may be on its way
    { sha256: "ab".repeat(32), size: 40, type: "application/pdf", createdAt: weekAgo }, // the fixture's PDF
  ]);
  const unused = (await unusedFiles()).map((f) => f.sha256);
  assert.ok(unused.includes("7".repeat(64)));
  assert.ok(!unused.includes(listed));
  assert.ok(!unused.includes("8".repeat(64)));
  assert.ok(!unused.includes("ab".repeat(32)));
});

test("leaders see what lets their team receive sets", async () => {

  await people("ps1", "ps2");
  const team = await T.createTeam("ps1", "Status");
  await T.joinTeam(team.invite!.code, "ps2");
  assert.equal((await teamPlanStatus(team.team.id)).from, "beta");
  assert.equal((await T.teamDetail(team.team.id, "ps1")).plan?.receives, true);
  assert.equal("plan" in (await T.teamDetail(team.team.id, "ps2")), false); // band doesn't see it
  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  assert.deepEqual(await teamPlanStatus(team.team.id), { receives: false, from: "none" });
  await recordEntitlement({ userId: "ps1", plan: "leader", source: "grant", externalId: "grant:ps1", status: "active", endsAt: null, renews: false });
  assert.equal((await teamPlanStatus(team.team.id)).from, "leader");
  await recordEntitlement({ teamId: team.team.id, plan: "church", source: "stripe", externalId: "sub_ps", status: "active", endsAt: later(20), renews: true });
  const s = await teamPlanStatus(team.team.id);
  assert.equal(s.from, "team");
  assert.equal(s.renews, true);
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
});

test("the beta ends at the end of its day, US Central time", async () => {
  await people("bt");
  assert.equal(betaEndsAt("2027-01-31")!.toISOString(), "2027-02-01T05:59:59.999Z");
  await setOwnerSetting("betaEnds", "2020-01-01", "owner"); // passed: no more free Leader
  assert.deepEqual([(await planFor("bt")).name, (await planFor("bt")).source], ["band", "free"]);
  await setOwnerSetting("betaEnds", "", "owner"); // no end date
  assert.deepEqual(await planFor("bt"), { name: "leader", source: "beta", until: null, includes: ["planning", "production"] });
  await setOwnerSetting("betaEnds", "2999-12-31", "owner");
  assert.equal((await planFor("bt")).until, "3000-01-01T05:59:59.999Z");
  await assert.rejects(setOwnerSetting("betaEnds", "soon", "owner"));
  await setOwnerSetting("betaEnds", "2027-01-31", "owner");
});
