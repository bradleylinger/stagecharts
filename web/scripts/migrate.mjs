// Applies drizzle/ migrations to the production database before a production build. Each migration runs once;
// Drizzle records what it applied in its own table. Previews and local builds skip this.
import path from "node:path";
import { drizzle } from "drizzle-orm/neon-http";
import { migrate } from "drizzle-orm/neon-http/migrator";

const url = process.env.DATABASE_URL;
if (process.env.VERCEL_ENV !== "production") {
  console.log("migrate: not a production build, skipping");
} else if (!url) {
  console.log("migrate: DATABASE_URL isn't set, skipping");
} else {
  await migrate(drizzle(url), { migrationsFolder: path.join(process.cwd(), "drizzle") });
  console.log("migrate: database is up to date");
}
