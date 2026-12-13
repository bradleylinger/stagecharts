# Cues website API

What the Cues app (and the band pages) use on https://www.usecues.app. Everything under `/api/v1` stays backward
compatible: new fields are added, old ones keep their meaning, and a breaking change would go under `/api/v2`.

**Sign-in.** The app sends its Clerk session token as `Authorization: Bearer …`; a browser sends Clerk's cookie.
Without either, signed-in routes answer `401`.

**Errors** are `{"error": "…"}` with a sentence written for the person, safe to show as is. Statuses the app
should expect:

| Status | Meaning |
| --- | --- |
| 400 | The request is malformed, or a file didn't arrive whole |
| 401 | Not signed in |
| 402 | Needs a plan: starting a team, or sending new sets to a team with no plan |
| 403 | Signed in, but not allowed (for example, band trying to send a set) |
| 404 | Not found, or not on that team |
| 409 | Conflicts with something else (a purchase that belongs to another account) |
| 429 | Too much at once (track uploads: 3 GB a person a day) |
| 413 / 415 | Too big / wrong file type |
| 503 | Paused by an owner for a while (sending sets, joining teams), or storage not set up |

**Fail open.** Nothing the app does on its own should wait on these answers. Keep the last good `GET /me` and
carry on without the site.

## Account

| Route | Body | Answer |
| --- | --- | --- |
| `GET /api/v1/me` | | `{user: {id, email, name, appAccountToken}, plan, teams: [{id, name, role, can: {sendSets, manage}}]}` |
| `DELETE /api/v1/me` | `{appleAuthorizationCode?}` | Deletes the account everywhere; with a fresh Sign in with Apple code, Apple's link is revoked too |
| `GET /api/v1/me/band-view` | | `{size, dark, chords, capo: {song: n}}`, how the person likes the band pages |
| `PATCH /api/v1/me/band-view` | only what changed | the whole view |

`plan` is `{name: "leader"|"band", source, tier?, until?, renews?, team?, includes}`:

- `source`: `beta`, `free`, `stripe`, `apple`, `grant` (given by an owner) or `team` (a Church team plan through a team
  the person leads, or is the production desk of);
- `tier`: `leader` or `church`; `until` is when it renews or ends (ISO time, or null for no end). For the beta it is
  when the beta ends (owners set the day; it ends at the end of that day, US Central time);
- `team`: `{id, name}` for a team plan;
- `includes`: `planning` and/or `production`. Check this, not `name`, for the booth's tools: a production member of a
  team with a Church team plan gets `{name: "band", source: "team", tier: "church", includes: ["production"]}`.

## Teams

| Route | Body | Answer |
| --- | --- | --- |
| `GET /api/v1/teams` | | the person's teams |
| `POST /api/v1/teams` | `{name}` | `201` the new team, led by them (needs a plan: `402`) |
| `POST /api/v1/teams/mine` | | the person's own team with its invite link, made on first use (`201` made, `200` existed) |
| `GET /api/v1/teams/{team}` | | `{team, members, settings: {sendSets, sendSetsChosen?}, can: {sendSets, manage}, invite?, plan?}`; `plan` (leaders) is `{receives, from: "team"\|"leader"\|"beta"\|"none", until?, renews?, seats?}`; `seats` (a Church team plan) is `{leaders, production}`, how many of each it covers |
| `PATCH /api/v1/teams/{team}` | `{name?, settings?: {sendSets: "leaders"\|"leaders-production"\|null}}` | the team (leaders) |
| `DELETE /api/v1/teams/{team}` | | deletes it (leaders) |
| `POST` / `DELETE /api/v1/teams/{team}/invite` | | a new invite link (the old one stops) / turns links off |
| `PATCH /api/v1/teams/{team}/members/{member}` | `{role: "leader"\|"band"\|"production"}` | the team (leaders; a team always keeps a leader) |
| `DELETE /api/v1/teams/{team}/members/{member}` | | `{removed, teamDeleted}`; your own ID leaves |
| `GET /api/v1/join/{code}` | | which team a code is for (no sign-in; rate-limited) |
| `POST /api/v1/join/{code}` | | joins as band |

Invite links are `https://www.usecues.app/join/{code}`. They open the iOS app when it's installed (universal link).

## Send to band

| Route | Body | Answer |
| --- | --- | --- |
| `PUT /api/v1/teams/{team}/sets/{set}` | the band copy (gzip allowed, up to 40 MB unpacked) | the set's summary with the band page's `url` |
| `GET /api/v1/teams/{team}/sets` | | `{sets: [{id, teamId, name, day, songCount, sentAt, url}]}`, newest service first |
| `GET /api/v1/teams/{team}/sets/{set}` | | the set as the band pages show it |
| `DELETE /api/v1/teams/{team}/sets/{set}` | | takes it off the team |
| `GET /api/v1/teams/{team}/sets/{set}/files/{sha}` | | a PDF, or `302` to a practice track (signed, 6 hours, seekable) |
| `GET /api/v1/teams/{team}/sets/{set}/bundle` | | the set as the app imports it: `{format: 1, sentAt, teamId, set, songs: [{fileName, chordPro, tempo?, recordingKey?, partShifts?, notes?, pdf?}]}` (any member) |

The band copy is SetBundle format 1 plus `web: {version: 1, day, items: [...]}`; see `src/lib/sets.ts` for every field.
Each song item can carry `pdf: {sha256, size}` and `tracks: [{label, kind: "recording"|"part", sha256, size, type,
durationSeconds?, keyShift}]`. `keyShift` is the semitones a track must move to be in the set's key. Who can send is the
team's choice (`can.sendSets`).

## Files: PDFs and practice tracks

Files are named by their SHA-256 (lowercase hex) and stored once, however many sets use them.

1. `POST /api/v1/files/missing` `{sha256: [...]}` answers `{missing: [...]}`, the ones the site doesn't have.
2. A PDF (up to 4 MB): `PUT /api/v1/files/{sha}` with `Content-Type: application/pdf` and the bytes.
3. A practice track (up to 300 MB; m4a/AAC, mp3, wav, flac; send AAC where you can):
   - `POST /api/v1/files/{sha}/upload` `{size, type}` answers `{stored: true}`, or `{stored: false, uploadId, method:
     "PUT", url, headers, expiresAt}`;
   - PUT the bytes to `url` with exactly `headers` within two hours (a different size is refused);
   - `POST /api/v1/files/{sha}/done` `{uploadId}`: the site checks the hash, then answers `{stored: true}`. A `400` means
     it didn't arrive whole: upload it again.
4. Send the set once its files are stored. A file that isn't there yet is left off the band page.

Only people who can send sets to some team can upload.

## Purchases

| Route | Body | Answer |
| --- | --- | --- |
| `POST /api/v1/purchases/apple` | `{signedTransaction, teamId?}` | `{plan: "leader"\|"church", status: "active"\|"expired"\|"refunded"}` |
| `POST /api/v1/purchases/stripe/checkout` | `{plan: "leader"\|"church", period: "monthly"\|"yearly", teamId?, teamName?}` | `{url}`: Stripe's checkout page |
| `POST /api/v1/purchases/stripe/portal` | | `{url}`: Stripe's page for cards, invoices and cancelling |

Free TestFlight and sandbox purchases answer `402` unless an owner turns on "Count App Store test purchases". Only
subscriptions count. Buy with StoreKit's `appAccountToken` set to `user.appAccountToken` from `GET /me`. `signedTransaction` is the
transaction's `jwsRepresentation`. A Church team plan goes on `teamId` if the buyer leads that team. Product IDs name the
plan: any ID with a `leader` or `church` part, like `cues.leader.monthly`.

Apple's own notifications arrive at `POST /api/apple/store-notifications` (App Store Server Notifications v2) and
`POST /api/apple/notifications` (Sign in with Apple).

Stripe is for the web and the Mac: open the `url` from checkout in a browser. Church team needs `teamId` (a team the
buyer leads) or `teamName` (a new team, made with the buyer as leader when the payment goes through). Checkout answers
`403` while plans aren't on sale (owners can always buy, to test), `409` when the buyer (or the team) already has that
plan, `429` after 30 tries an hour. After paying, Stripe returns them to `/account`; the plan shows in `GET /me` once
Stripe's notice arrives, usually within seconds. The portal answers `404` if they never bought on the web. Stripe's
notices arrive at `POST /api/stripe/webhook`; only the event ID is used, and the event is fetched back from Stripe.
Deleting an account stops its Stripe subscriptions renewing; what was paid for runs to the end of its period.

## Feedback tickets

| Route | Body | Answer |
| --- | --- | --- |
| `GET /api/v1/tickets` | | `{tickets: bool}` (set up or not) |
| `POST /api/v1/tickets` | `{kind, title, details, name?, email?, appDetails?}` | `201 {ticket: {receipt, id, key}}` |
| `POST /api/v1/tickets/lookup` | `{receipts: [...]}` | `{tickets: [...], gone: [...]}` |
| `POST /api/v1/tickets/reply` | `{receipt, text, name?, email?}` | `{ticket}` |
| `POST /api/v1/tickets/close` | `{receipt, note?, name?, email?}` | `{ticket}` |
