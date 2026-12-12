import "server-only";
import { createHmac, timingSafeEqual } from "node:crypto";
import {
  getFeedback,
  isClosedStatus,
  listComments,
  type UBComment,
  type UBFeedback,
} from "./userback";

// Tickets for the app's Settings → Feedback. There are no accounts yet, so a ticket belongs to whoever holds its
// receipt: when the app sends a report the server answers with a receipt (the ticket's id, signed with
// TICKET_SECRET), the app keeps it, and only a valid receipt can read, reply to or close that ticket. Nothing is
// stored on the server. Once the site has accounts, tickets can also be linked to them.

export type TicketKind = "bug" | "feature" | "general";

export const ubType: Record<TicketKind, UBFeedback["feedbackType"]> = {
  bug: "Bug",
  feature: "Idea",
  general: "General",
};
const kindOf: Record<string, TicketKind> = { Bug: "bug", Idea: "feature", General: "general", Task: "general" };

/** Marks where the report's app/device details start in the Userback description (not shown back in the app). */
export const detailsMarker = "\n\n— Sent from Cues —\n";
/** The report without its details: the current marker, or the one older reports have (from before the rename). */
const withoutDetails = (description: string) => description.split(detailsMarker)[0].split("\n\n— Sent from StageCharts —\n")[0];

function secret(): string {
  const s = process.env.TICKET_SECRET;
  if (!s || s.length < 32) throw new Error("TICKET_SECRET isn't set (32 or more characters)");
  return s;
}

function sign(id: number): string {
  return createHmac("sha256", secret()).update(`stagecharts-ticket:v1:${id}`).digest("base64url");
}

export function receiptFor(id: number): string {
  return `v1.${id}.${sign(id)}`;
}

/** The ticket id in a receipt, or null when the receipt isn't one this server made. */
export function idFromReceipt(receipt: unknown): number | null {
  if (typeof receipt !== "string" || receipt.length > 200) return null;
  const m = /^v1\.(\d{1,15})\.([A-Za-z0-9_-]{43})$/.exec(receipt);
  if (!m) return null;
  const id = Number(m[1]);
  const given = Buffer.from(m[2]);
  const expected = Buffer.from(sign(id));
  return given.length === expected.length && timingSafeEqual(given, expected) ? id : null;
}

export type TicketMessage = {
  id: number;
  from: "you" | "team";
  name: string | null;
  text: string;
  created: string;
};

export type Ticket = {
  receipt: string;
  id: number;
  key: string | null;
  kind: TicketKind;
  title: string;
  details: string;
  status: { name: string; color: string | null };
  closed: boolean;
  created: string;
  modified: string;
  messages: TicketMessage[];
};

/** Comments the reporter can see: public ones (the team's private notes stay private). */
export function visibleMessages(comments: UBComment[]): TicketMessage[] {
  return comments
    .filter((c) => c.isPublic === true)
    .map((c) => ({
      id: c.id,
      // Comments sent from the app carry the reporter as a guest; the team's are written by a Userback user.
      from: c.guestName || c.guestEmail ? "you" : "team",
      name: c.guestName ?? null,
      text: c.comment,
      created: c.created,
    }));
}

export function ticketFrom(f: UBFeedback, comments: UBComment[]): Ticket {
  const messages = visibleMessages(comments);
  const latest = [f.modified ?? f.created, ...messages.map((m) => m.created)].sort().at(-1)!;
  return {
    receipt: receiptFor(f.id),
    id: f.id,
    key: f.feedbackKey ?? null,
    kind: kindOf[f.feedbackType] ?? "general",
    title: f.title,
    details: withoutDetails(f.description),
    status: { name: f.Workflow?.name ?? "Open", color: f.Workflow?.color ?? null },
    closed: isClosedStatus(f.Workflow?.name),
    created: f.created,
    modified: latest,
    messages,
  };
}

export async function loadTicket(id: number): Promise<Ticket> {
  const [f, comments] = await Promise.all([getFeedback(id), listComments(id)]);
  return ticketFrom(f, comments);
}

/** Reporter emails: the one they gave, or USERBACK_REPORTER_EMAIL (Userback needs an email on every report). */
export function reporterEmail(given: unknown): string {
  const e = typeof given === "string" ? given.trim() : "";
  if (/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e) && e.length <= 255) return e;
  return process.env.USERBACK_REPORTER_EMAIL ?? "reporter@stagecharts.invalid";
}

export function text(v: unknown, max: number): string {
  return typeof v === "string" ? v.trim().slice(0, max) : "";
}
