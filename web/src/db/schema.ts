import { date, index, integer, jsonb, pgEnum, pgTable, primaryKey, text, timestamp, uuid } from "drizzle-orm/pg-core";

// Accounts live in Clerk; everything we know about a person beyond that lives here, keyed by their Clerk user ID.
// Change this file, then run `npm run db:generate` to write the next migration into drizzle/.

const at = (name: string) => timestamp(name, { withTimezone: true }).notNull().defaultNow();

export const users = pgTable("users", {
  id: text("id").primaryKey(), // Clerk user ID, e.g. user_2abc…
  email: text("email"),
  name: text("name"),
  createdAt: at("created_at"),
  seenAt: at("seen_at"),
  /** How the person likes charts on the band pages (text size, dark, chords, capo per song), on every device. */
  bandView: jsonb("band_view"),
  /** Given to the App Store with each purchase (appAccountToken), so a purchase finds its account. */
  appAccountToken: uuid("app_account_token").notNull().unique().defaultRandom(),
  /** Their customer in Stripe, made the first time they buy on the web. */
  stripeCustomerId: text("stripe_customer_id").unique(),
});

/** A team's roles match the app's device roles: lead, band and production. */
export const teamRole = pgEnum("team_role", ["leader", "band", "production"]);

export const teams = pgTable("teams", {
  id: uuid("id").primaryKey().defaultRandom(),
  name: text("name").notNull(),
  createdBy: text("created_by").references(() => users.id, { onDelete: "set null" }),
  /** The secret part of the team's invite link, /join/<code>. Null while the link is turned off. */
  inviteCode: text("invite_code").unique(),
  /** Choices the team's leaders made (see src/lib/settings.ts); anything not chosen follows the owners' default. */
  settings: jsonb("settings"),
  createdAt: at("created_at"),
});

export const memberships = pgTable(
  "memberships",
  {
    teamId: uuid("team_id")
      .notNull()
      .references(() => teams.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    role: teamRole("role").notNull(),
    createdAt: at("created_at"),
  },
  (t) => [primaryKey({ columns: [t.teamId, t.userId] }), index("memberships_user_id").on(t.userId)],
);

/**
 * A set a leader sent to their team: the app's set ID, so sending again replaces it. `chart` is what the band
 * pages show (cleaned on the way in); `source` is the rest of the band copy (ChordPro text and so on), kept for the
 * full web version.
 */
export const sets = pgTable(
  "sets",
  {
    teamId: uuid("team_id")
      .notNull()
      .references(() => teams.id, { onDelete: "cascade" }),
    id: uuid("id").notNull(),
    name: text("name").notNull(),
    /** The service day as the leader's device saw it; null for a set without a date. */
    day: date("day", { mode: "string" }),
    songCount: integer("song_count").notNull(),
    chart: jsonb("chart").notNull(),
    source: jsonb("source").notNull(),
    sentBy: text("sent_by").references(() => users.id, { onDelete: "set null" }),
    sentAt: at("sent_at"),
  },
  (t) => [primaryKey({ columns: [t.teamId, t.id] })],
);

/** A PDF in Blob storage, named by its SHA-256, so a song in many sets is stored once. */
export const files = pgTable("files", {
  sha256: text("sha256").primaryKey(),
  size: integer("size").notNull(),
  type: text("type").notNull(),
  uploadedBy: text("uploaded_by").references(() => users.id, { onDelete: "set null" }),
  createdAt: at("created_at"),
});

/** Owner settings (the /admin page): one row per setting that differs from its default in src/lib/settings.ts. */
export const settings = pgTable("settings", {
  key: text("key").primaryKey(),
  value: jsonb("value").notNull(),
  updatedBy: text("updated_by"),
  updatedAt: at("updated_at"),
});

/** The two paid plans. Band is free and needs no record. */
export const planName = pgEnum("plan_name", ["leader", "church"]);

/**
 * One row per purchase or grant, wherever it was made: Stripe (Mac and web), the App Store (iPad and iPhone), or
 * an owner's grant on /admin. A Leader plan belongs to a person; a Church team plan to a team (its first three
 * leaders get it). What someone can do is worked out from these rows in src/lib/plans.ts.
 */
export const entitlements = pgTable(
  "entitlements",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    userId: text("user_id").references(() => users.id, { onDelete: "cascade" }),
    teamId: uuid("team_id").references(() => teams.id, { onDelete: "cascade" }),
    plan: planName("plan").notNull(),
    /** stripe, apple or grant */
    source: text("source").notNull(),
    /** The provider's ID for it (Stripe subscription, Apple original transaction), so updates find the same row. */
    externalId: text("external_id").unique(),
    /** active, trialing, past_due (still on while payment is retried), canceled, expired or refunded */
    status: text("status").notNull(),
    /** When it ends or renews; null for a grant with no end. Past this it's over unless renewed. */
    endsAt: timestamp("ends_at", { withTimezone: true }),
    /** Whether it renews at endsAt (false once someone cancels; it still runs to endsAt). */
    renews: integer("renews").notNull().default(1),
    /** Provider details worth keeping: price or product, monthly or yearly, Stripe customer. */
    detail: jsonb("detail"),
    createdAt: at("created_at"),
    updatedAt: at("updated_at"),
  },
  (t) => [index("entitlements_user").on(t.userId), index("entitlements_team").on(t.teamId)],
);
