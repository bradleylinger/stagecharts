import { index, pgEnum, pgTable, primaryKey, text, timestamp, uuid } from "drizzle-orm/pg-core";

// Accounts live in Clerk; everything we know about a person beyond that lives here, keyed by their Clerk user ID.
// Change this file, then run `npm run db:generate` to write the next migration into drizzle/.

const at = (name: string) => timestamp(name, { withTimezone: true }).notNull().defaultNow();

export const users = pgTable("users", {
  id: text("id").primaryKey(), // Clerk user ID, e.g. user_2abc…
  email: text("email"),
  name: text("name"),
  createdAt: at("created_at"),
  seenAt: at("seen_at"),
});

/** A team's roles match the app's device roles: lead, band and production. */
export const teamRole = pgEnum("team_role", ["leader", "band", "production"]);

export const teams = pgTable("teams", {
  id: uuid("id").primaryKey().defaultRandom(),
  name: text("name").notNull(),
  createdBy: text("created_by").references(() => users.id, { onDelete: "set null" }),
  /** The secret part of the team's invite link, /join/<code>. Null while the link is turned off. */
  inviteCode: text("invite_code").unique(),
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
