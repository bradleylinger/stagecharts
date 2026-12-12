// Service days are calendar days ("2026-12-13") from the leader's device, so they're shown without time zones.

const at = (day: string) => new Date(`${day}T12:00:00Z`);

/** "Sunday, December 13" (with the year when it isn't this year). */
export function dayText(day: string, today = new Date()): string {
  const d = at(day);
  const sameYear = d.getUTCFullYear() === today.getFullYear();
  return d.toLocaleDateString("en-US", { weekday: "long", month: "long", day: "numeric", ...(sameYear ? {} : { year: "numeric" }), timeZone: "UTC" });
}

/** Today as "2026-12-13" in the reader's (or the server's) time zone. */
export function todayDay(now = new Date()): string {
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
}

/**
 * Today for the band list, on a server that runs on UTC: half a day's grace keeps Sunday's set "coming up" through
 * Sunday evening in the Americas.
 */
export function serviceToday(): string {
  return todayDay(new Date(Date.now() - 12 * 3_600_000));
}

/** Coming up (soonest first), then earlier (latest first), then sets without a date (latest sent first). */
export function groupByDay<T extends { day: string | null; sentAt: string }>(sets: T[], today: string) {
  const byDay = (a: T, b: T) => (a.day! < b.day! ? -1 : a.day! > b.day! ? 1 : b.sentAt.localeCompare(a.sentAt));
  return {
    upcoming: sets.filter((s) => s.day && s.day >= today).sort(byDay),
    earlier: sets.filter((s) => s.day && s.day < today).sort((a, b) => byDay(b, a)),
    undated: sets.filter((s) => !s.day).sort((a, b) => b.sentAt.localeCompare(a.sentAt)),
  };
}
