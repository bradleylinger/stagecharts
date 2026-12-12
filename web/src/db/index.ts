import "server-only";
import path from "node:path";
import { drizzle } from "drizzle-orm/neon-http";
import * as schema from "./schema";

// On Vercel, DATABASE_URL comes from the Neon integration. On a Mac without it, `next dev` uses PGlite, an
// in-process Postgres kept in .pglite/, so the site runs locally without a database server.

type Db = ReturnType<typeof drizzle<typeof schema>>;
let ready: Promise<Db> | undefined;

export function db(): Promise<Db> {
  ready ??= open();
  return ready;
}

export const databaseConfigured = () => Boolean(process.env.DATABASE_URL) || process.env.NODE_ENV === "development";

async function open(): Promise<Db> {
  const url = process.env.DATABASE_URL;
  if (url) return drizzle(url, { schema });
  if (process.env.NODE_ENV !== "development") throw new Error("DATABASE_URL isn't set.");

  const { PGlite } = await import("@electric-sql/pglite");
  const { drizzle: local } = await import("drizzle-orm/pglite");
  const { migrate } = await import("drizzle-orm/pglite/migrator");
  // PGLITE_DIR=memory:// gives the tests a fresh database each run.
  const pg = local(new PGlite(process.env.PGLITE_DIR ?? path.join(process.cwd(), ".pglite")), { schema });
  await migrate(pg, { migrationsFolder: path.join(process.cwd(), "drizzle") });
  // Both drivers share Drizzle's Postgres query builder; only transactions differ, and the site doesn't use them.
  return pg as unknown as Db;
}
