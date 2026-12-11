import "server-only";

// Userback's REST API (https://docs.userback.io/reference). The API token has full access to the whole Userback
// account, so it only ever lives here on the server (env USERBACK_API_TOKEN) and is never sent to the app.

const base = () => (process.env.USERBACK_API_BASE ?? "https://rest.userback.io/1.0").replace(/\/$/, "");

export class UserbackError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

export function userbackConfigured(): boolean {
  return Boolean(process.env.USERBACK_API_TOKEN);
}

async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
  const token = process.env.USERBACK_API_TOKEN;
  if (!token) throw new UserbackError(503, "Userback isn't set up on the server");
  const res = await fetch(base() + path, {
    method,
    headers: {
      authorization: `Bearer ${token}`,
      accept: "application/json",
      ...(body === undefined ? {} : { "content-type": "application/json" }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
    cache: "no-store",
  });
  if (!res.ok) {
    // Userback's own error text stays in the server log; the app gets a plain status.
    console.error(`Userback ${method} ${path} → ${res.status}: ${(await res.text()).slice(0, 500)}`);
    throw new UserbackError(res.status === 404 ? 404 : 502, `Userback answered ${res.status}`);
  }
  return (await res.json()) as T;
}

type Page<T> = { data: T[] };

export type UBWorkflow = { id: number; name: string; sort?: number; color?: string };

export type UBFeedback = {
  id: number;
  feedbackKey?: string | null;
  projectId: number;
  feedbackType: "General" | "Bug" | "Idea" | "Task";
  title: string;
  description: string;
  email?: string;
  name?: string;
  created: string;
  modified?: string;
  Workflow?: UBWorkflow | null;
};

export type UBComment = {
  id: number;
  feedbackId: number;
  userId?: number | null;
  replyCommentId?: number | null;
  isPublic?: boolean;
  guestEmail?: string | null;
  guestName?: string | null;
  comment: string;
  created: string;
  modified?: string;
};

let projectIdCache: number | undefined;

/** USERBACK_PROJECT_ID, or the account's first project that isn't archived. */
export async function projectId(): Promise<number> {
  const fromEnv = Number(process.env.USERBACK_PROJECT_ID);
  if (fromEnv) return fromEnv;
  if (projectIdCache) return projectIdCache;
  const projects = await call<Page<{ id: number; isArchived?: boolean }>>("GET", "/project?limit=50");
  const p = projects.data.find((p) => !p.isArchived) ?? projects.data[0];
  if (!p) throw new UserbackError(503, "No Userback project");
  projectIdCache = p.id;
  return p.id;
}

export function createFeedback(body: {
  projectId: number;
  email: string;
  name?: string;
  feedbackType: UBFeedback["feedbackType"];
  title: string;
  description: string;
}): Promise<UBFeedback> {
  return call("POST", "/feedback", body);
}

export function getFeedback(id: number): Promise<UBFeedback> {
  return call("GET", `/feedback/${id}`);
}

export function setWorkflow(id: number, workflowId: number): Promise<UBFeedback> {
  return call("PATCH", `/feedback/${id}`, { Workflow: { id: workflowId } });
}

/** The comments on one feedback, oldest first. */
export async function listComments(feedbackId: number): Promise<UBComment[]> {
  const filter = encodeURIComponent(`feedbackId eq ${feedbackId}`);
  const page = await call<Page<UBComment>>("GET", `/feedback/comment?filter=${filter}&limit=50&sort=created,asc`);
  // Only ever this feedback's comments, whatever the filter did.
  return page.data.filter((c) => c.feedbackId === feedbackId);
}

export function createComment(body: {
  feedbackId: number;
  comment: string;
  isPublic: boolean;
  guestName?: string;
  guestEmail?: string;
}): Promise<UBComment> {
  return call("POST", "/feedback/comment", body);
}

let workflowsCache: { at: number; list: UBWorkflow[] } | undefined;

export async function workflows(): Promise<UBWorkflow[]> {
  if (workflowsCache && Date.now() - workflowsCache.at < 10 * 60_000) return workflowsCache.list;
  const page = await call<Page<UBWorkflow>>("GET", "/workflow?limit=50");
  workflowsCache = { at: Date.now(), list: page.data };
  return page.data;
}

const closedNames = /^(closed|resolved|done|completed?|fixed)$/i;

/** Whether a status means the ticket is finished (USERBACK_CLOSED_STATUS, or a name like Closed or Resolved). */
export function isClosedStatus(name: string | undefined | null): boolean {
  if (!name) return false;
  const configured = process.env.USERBACK_CLOSED_STATUS;
  if (configured && name.localeCompare(configured, undefined, { sensitivity: "accent" }) === 0) return true;
  return closedNames.test(name.trim());
}

/** The status a reporter's "Close" moves a ticket to. */
export async function closedWorkflow(): Promise<UBWorkflow> {
  const list = await workflows();
  const configured = process.env.USERBACK_CLOSED_STATUS;
  const found =
    (configured && list.find((w) => w.name.localeCompare(configured, undefined, { sensitivity: "accent" }) === 0)) ||
    list.find((w) => /^closed$/i.test(w.name)) ||
    list.find((w) => closedNames.test(w.name));
  if (!found) throw new UserbackError(503, "No closed status in Userback (set USERBACK_CLOSED_STATUS)");
  return found;
}
