# StageCharts website

The StageCharts site (Next.js, hosted on Vercel). For now it's the server the app talks to for feedback tickets;
the public site and a web viewer will grow here.

## Feedback tickets (`/api/v1/tickets`)

Settings → Feedback in the app sends reports here, and the server passes them to Userback. Userback's API token
can read and change the whole Userback account, so it stays on this server. There are no accounts yet: sending a
report returns a **receipt** (the ticket id signed with `TICKET_SECRET`), the app keeps it, and only that receipt
can see, reply to or close the ticket. Nothing is stored on the server.

| Route | Body | Answer |
| --- | --- | --- |
| `GET /api/v1/tickets` | | `{ tickets: bool }` (set up or not) |
| `POST /api/v1/tickets` | `{ kind, title, details, name?, email?, appDetails? }` | `201 { ticket: { receipt, id, key } }` |
| `POST /api/v1/tickets/lookup` | `{ receipts: [...] }` | `{ tickets: [...], gone: [...] }` |
| `POST /api/v1/tickets/reply` | `{ receipt, text, name?, email? }` | `{ ticket }` |
| `POST /api/v1/tickets/close` | `{ receipt, note?, name?, email? }` | `{ ticket }` |

The app shows only **public** comments, so the team's private notes in Userback stay private. Write replies to
the reporter as public comments.

Settings: see `.env.example`. Add a Vercel Firewall rate-limit rule for `POST /api/v1/tickets`.

## Local work

```sh
cp .env.example .env.local   # fill in
npm run dev
```
