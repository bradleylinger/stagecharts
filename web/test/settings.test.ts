import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { account } from "@/lib/account";
import { isOwner } from "@/lib/owners";
import * as S from "@/lib/sets";
import { ownerSettings, setOwnerSetting } from "@/lib/settings";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

const fixture = JSON.parse(readFileSync(path.join(__dirname, "fixtures/set.json"), "utf8"));
const sent = () => structuredClone(fixture);

test("owner settings: code defaults, changes, and back to default", async () => {
  assert.deepEqual(await ownerSettings(), {
    sendingSets: true,
    joiningTeams: true,
    betaLeaderForEveryone: true,
    betaEnds: "2027-01-31",
    churchLeaderSeats: 3,
    churchProductionSeats: 2,
    plansOnSale: false,
    stripeTax: false,
    testPurchases: false,
    teamSendSets: "leaders",
  });
  await setOwnerSetting("teamSendSets", "leaders-production", "owner");
  assert.equal((await ownerSettings()).teamSendSets, "leaders-production");
  await setOwnerSetting("teamSendSets", "leaders", "owner");
  assert.equal((await ownerSettings()).teamSendSets, "leaders");
  await assert.rejects(setOwnerSetting("teamSendSets", "everyone", "owner"));
  await assert.rejects(setOwnerSetting("sendingSets", "yes", "owner"));
  await assert.rejects(setOwnerSetting("nope", true, "owner"));
});

test("only the listed owners are owners", () => {
  process.env.OWNER_USER_IDS = " user_a , user_b";
  assert.ok(isOwner("user_a"));
  assert.ok(isOwner("user_b"));
  assert.ok(!isOwner("user_c"));
  assert.ok(!isOwner(null));
  delete process.env.OWNER_USER_IDS;
  assert.ok(!isOwner("user_a"));
});

test("who can send sets: the team's choice, else the owners' default", async () => {
  await people("lead", "band", "booth");
  const team = (await T.ownTeam("lead")).detail;
  const id = team.team.id;
  await T.joinTeam(team.invite!.code, "band");
  await T.joinTeam(team.invite!.code, "booth");
  await T.setRole(id, "lead", "booth", "production");

  assert.deepEqual((await T.teamDetail(id, "booth")).can, { sendSets: false, manage: false });
  assert.deepEqual((await T.teamDetail(id, "lead")).settings, { sendSets: "leaders", sendSetsChosen: false });
  await refused(S.putSet(id, fixture.set.id, "booth", sent()), 403);

  // The team lets production send.
  await refused(T.updateTeam(id, "booth", { settings: { sendSets: "leaders-production" } }), 403);
  await refused(T.updateTeam(id, "lead", { settings: { sendSets: "everyone" } }), 400);
  await refused(T.updateTeam(id, "lead", { settings: { colour: "red" } }), 400);
  await refused(T.updateTeam(id, "lead", {}), 400);
  const d = await T.updateTeam(id, "lead", { settings: { sendSets: "leaders-production" } });
  assert.deepEqual(d.settings, { sendSets: "leaders-production", sendSetsChosen: true });
  assert.ok((await T.teamDetail(id, "booth")).can.sendSets);
  assert.ok(!(await T.teamDetail(id, "band")).can.sendSets);
  await S.putSet(id, fixture.set.id, "booth", sent());
  assert.ok((await S.bandSet(id, fixture.set.id, "booth")).canSend);
  assert.ok(!(await S.bandSet(id, fixture.set.id, "band")).canSend);
  await refused(S.putSet(id, fixture.set.id, "band", sent()), 403);
  await refused(S.deleteSet(id, fixture.set.id, "band"), 403);
  assert.ok((await account("booth")).teams[0].can.sendSets);

  // Back to the default, which the owners then change.
  await T.updateTeam(id, "lead", { settings: { sendSets: null } });
  await refused(S.putSet(id, fixture.set.id, "booth", sent()), 403);
  await setOwnerSetting("teamSendSets", "leaders-production", "owner");
  assert.ok((await T.teamDetail(id, "booth")).can.sendSets, "teams that haven't chosen follow the default");
  await T.updateTeam(id, "lead", { settings: { sendSets: "leaders" } });
  assert.ok(!(await T.teamDetail(id, "booth")).can.sendSets, "a team's own choice wins");
  await setOwnerSetting("teamSendSets", "leaders", "owner");

  // Renaming still works, alone or with settings.
  assert.equal((await T.updateTeam(id, "lead", { name: "Booth crew" })).team.name, "Booth crew");
});

test("owner switches pause sending, joining and starting teams", async () => {
  await people("lead2", "newbie");
  const team = (await T.ownTeam("lead2")).detail;

  await setOwnerSetting("sendingSets", false, "owner");
  await refused(S.putSet(team.team.id, fixture.set.id, "lead2", sent()), 503);
  await setOwnerSetting("sendingSets", true, "owner");
  await S.putSet(team.team.id, fixture.set.id, "lead2", sent());

  await setOwnerSetting("joiningTeams", false, "owner");
  await refused(T.joinTeam(team.invite!.code, "newbie"), 503);
  await setOwnerSetting("joiningTeams", true, "owner");
  assert.ok((await T.joinTeam(team.invite!.code, "newbie")).joined);

  await setOwnerSetting("betaLeaderForEveryone", false, "owner");
  await refused(T.createTeam("newbie", "Mine"), 402);
  assert.deepEqual((await account("newbie")).plan, { name: "band", source: "free", includes: [] });
  await setOwnerSetting("betaLeaderForEveryone", true, "owner");
  assert.deepEqual((await account("newbie")).plan, { name: "leader", source: "beta", until: "2027-02-01T05:59:59.999Z", includes: ["planning", "production"] });
});
