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
