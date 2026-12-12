// Everything that names the product lives here, so a rename is one edit.
export const brand = {
  name: "Cues",
  tagline: "The service assistant that's connected to all your gear.",
  siteURL: "https://usecues.app",
  /** Where the site is actually served (the bare domain redirects here). Links the app opens must use it: Apple's
   * universal links don't follow redirects. */
  wwwURL: "https://www.usecues.app",
  supportEmail: "support@usecues.app",
  testFlightURL: "https://testflight.apple.com/join/auRsNUqY",
  macDownloadURL: "https://github.com/bradleylinger/stagecharts/releases/latest",
  requirements: { ios: "iOS and iPadOS 17", mac: "macOS 14" },
} as const;

// Approved 2026-12-10. Shown as "after the beta" until launch.
export const plans = [
  {
    name: "Band",
    who: "Everyone who follows a leader",
    price: "Free",
    per: "always",
    includes: ["Charts and set lists, following the leader", "Your own capo, text size, notes and dark mode", "Or follow along in any web browser"],
  },
  {
    name: "Leader",
    who: "One worship leader or player",
    price: "$39",
    per: "a year, or $4.99 a month",
    includes: ["Your library and sets on all your devices", "Planning Center, click, pads and backing tracks", "Pedals, Helix presets, MIDI gear and ProPresenter"],
  },
  {
    name: "Church team",
    who: "Worship and production together",
    price: "$149",
    per: "a year, or $14.99 a month",
    includes: ["Up to three leaders", "Mixer scenes and the mix assistant", "ATEM cameras and the livestream assistant"],
  },
] as const;
