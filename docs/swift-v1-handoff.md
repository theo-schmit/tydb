# Swift v1 handoff (2026-12-27, after the "feel" pass)

- Branch `feat/swift-v1`. Theo approved this build for the internal group and External Friends (Dec 27). Later builds:
  internal, unless Theo says otherwise. Never merge to `main` (it autopublishes the web shell) without Theo.
- Design: Faithful, everywhere. Header row sits flush under the safe area (pill midY 77 on iPhone 17). Its host has one
  fixed height; the lane title comes in under the row, and its 30 pt come out of the caption, never out of the media.
- The website (`feed-client.tsx`) is the spec: search opens a lane to the right, "random" goes home, start-screen
  topics open a new spine, the start screen is the page above the feed and leaving it returns to where you were.
- Swipes never wait for a slide. A touch mid-slide counts the page being slid to as reached (`PagerViewController.freeze`),
  keeps the pages still showing (`trail`), and the next flick goes one further (`PagerMath.pageDelta(start:)`).
- Player controls are hidden until used: pausing shows them and keeps them, resuming clears them after 0.5 s, a tap in the
  bottom 54 pt shows them for 1.2 s without pausing. Taps act on touch-up everywhere. In the outer thirds a second tap
  within 0.28 s takes the first one's pause back and skips 5 s, showing only "+5s" / "-5s".
- The "…" menu: Autoplay (off by default, remembered; next at the end of a video, or 5 s on an image), Grid View, Settings.
- Tests: `tyDBTests` (unit + real-engine playback), `NativeFeelUITests` (this pass), `NativeAuditUITests` (every control),
  `NativeEngineUITests`, `NativeUIChromeTests`, `tyDBUITests` (web shell). `TEST_RUNNER_TYDB_LIVE=1` enables
  `testLiveFeed`: read-only on the server, saves one item to the simulator's Photos.
- If simulator videos say `playing=1` while `t` stays 0.00, or the app freezes for seconds at a time, check the Mac first:
  `afplay` on a system sound. When the Mac's audio is hung nothing with a sound track advances.
