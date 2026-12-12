import assert from "node:assert/strict";
import { test } from "node:test";
import * as T from "@/lib/teams";
import { people, refused } from "./helpers";

test("teams: own team, invites, joining, roles, leaving", async () => {
  await people("lead", "band", "prod", "outsider");

  const own = await T.ownTeam("lead");
  assert.ok(own.created);
  assert.equal(own.detail.team.name, "Pat's team");
  assert.equal(own.detail.team.role, "leader");
  assert.match(own.detail.invite!.code, /^[a-z2-9]{10}$/);
  assert.equal((await T.ownTeam("lead")).detail.team.id, own.detail.team.id, "found again, not duplicated");
  const team = own.detail.team.id;
  const code = own.detail.invite!.code;

  const preview = await T.invitePreview(code.toUpperCase());
  assert.deepEqual(preview, { team: { id: team, name: "Pat's team" }, leader: "Pat" });
  assert.equal(await T.invitePreview("nope"), null);

  const joined = await T.joinTeam(code, "band");
  assert.ok(joined.joined);
  assert.equal(joined.detail.team.role, "band");
  assert.equal(joined.detail.invite, undefined, "band sees no invite link");
  assert.equal(joined.detail.members.find((m) => m.id === "lead")?.email, null, "band can't see the leader's email");
  assert.equal(joined.detail.members.find((m) => m.you)?.email, "band@example.com");
  assert.equal((await T.joinTeam(code, "band")).joined, false, "joining twice changes nothing");
  await T.joinTeam(code, "prod");

  await refused(T.setRole(team, "band", "prod", "leader"), 403);
  await refused(T.setInvite(team, "band", true), 403);
  await refused(T.teamDetail(team, "outsider"), 404);
  await refused(T.teamDetail("not-a-uuid", "lead"), 404);
  await refused(T.setRole(team, "lead", "prod", "boss"), 400);
  assert.equal((await T.setRole(team, "lead", "prod", "production")).members.find((m) => m.id === "prod")?.role, "production");
  await refused(T.setRole(team, "lead", "lead", "band"), 409);
  await refused(T.removeMember(team, "lead", "lead"), 409);
  await refused(T.removeMember(team, "band", "prod"), 403);

  const fresh = await T.setInvite(team, "lead", true);
  assert.notEqual(fresh.invite!.code, code);
  await refused(T.joinTeam(code, "outsider"), 404);
  assert.equal((await T.setInvite(team, "lead", false)).invite, null);

  await refused(T.renameTeam(team, "lead", "   "), 400);
  assert.equal((await T.renameTeam(team, "lead", "  Grace   Worship ")).team.name, "Grace Worship");

  assert.equal((await T.removeMember(team, "band", "band")).teamDeleted, false);
  assert.equal((await T.removeMember(team, "lead", "prod")).teamDeleted, false);
  assert.equal((await T.removeMember(team, "lead", "lead")).teamDeleted, true, "the last person out deletes the team");
  assert.equal((await T.teamsOf("lead")).length, 0);

  const second = await T.createTeam("band", "Second band");
  await refused(T.deleteTeam(second.team.id, "prod"), 404);
  await T.deleteTeam(second.team.id, "band");
  assert.equal((await T.teamsOf("band")).length, 0);
});
