// Universal links: tells iOS that team invite links (https://www.usecues.app/join/<code>) open in the app when it's
// installed. Everything else stays in the browser, and /join still works as a web page without the app.
// Apple's CDN fetches this from the exact host in the app's entitlement (applinks:www.usecues.app), with no
// redirects, so it's served here on www. Change the app ID or paths only together with the app.

const association = {
  applinks: {
    details: [
      {
        appIDs: ["7XA8LJU26H.com.bradlinger.stagecharts"],
        components: [{ "/": "/join/*", comment: "Team invite links" }],
      },
    ],
  },
};

export function GET() {
  return Response.json(association, { headers: { "cache-control": "public, max-age=3600" } });
}
