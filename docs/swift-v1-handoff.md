# Swift v1 handoff (2026-12-27, after the "feel" pass)

- Branch `feat/swift-v1`. Theo approved this build for the internal group and External Friends (Dec 27). Later builds:
  internal, unless Theo says otherwise. Never merge to `main` (it autopublishes the web shell) without Theo.
- Design: Faithful, everywhere. Header row sits flush under the safe area (pill midY 77 on iPhone 17). Its host has one
  fixed height; the lane title sits under the row, and its 30 pt come out of the caption, never out of the media.
- The website (`feed-client.tsx`) is the spec: search opens a lane to the right, "random" goes home, start-screen
  topics open a new spine, the start screen is the page above the feed and leaving it returns to where you were.
- Swipes never wait for a slide. A touch mid-slide counts the page being slid to as reached (`PagerViewController.freeze`),
  keeps the pages still showing (`trail`), and the next flick goes one further (`PagerMath.pageDelta(start:)`).
- Sideways, pages only ever move sideways: each is laid out for its own lane beforehand, and a lane's title rides above its
  own page (`updateTitles`). Related lanes load for the meme in view and the next one, so the side page is there already.
- Random is always to the left. A feed that did not start from it (opened link, start-screen topic or search) keeps a
  shuffle ready there (`FeedStore.home`), and swiping right returns to the feed just left.
- Player controls are hidden until used: pausing shows them and keeps them, resuming clears them after 0.5 s, a tap in the
  bottom 54 pt shows them for 1.2 s without pausing. Taps act on touch-up everywhere. In the outer thirds a second tap
  within 0.28 s takes the first one's pause back and skips 5 s, showing only "+5s" / "-5s".
- Smoothness: `testTransitionsDoNotHitch` and `testSideSlidesAreAsSmoothAsVerticalOnes` print frame timings. Never ask an
  AVPlayer for its time on the main thread unless the answer is on screen (`tick`): it can block for whole frames.
- The "…" menu: Autoplay (off by default, remembered; next at the end of a video, or 5 s on an image), Grid View, Settings.
- Tests: `tyDBTests` (unit + real-engine playback), `NativeFeelUITests` (this pass), `NativeAuditUITests` (every control),
  `NativeEngineUITests`, `NativeUIChromeTests`, `tyDBUITests` (web shell). `TEST_RUNNER_TYDB_LIVE=1` enables
  `testLiveFeed`: read-only on the server, saves one item to the simulator's Photos.
- If simulator videos say `playing=1` while `t` stays 0.00, or the app freezes for seconds at a time, check the Mac first:
  `afplay` on a system sound. When the Mac's audio is hung nothing with a sound track advances.
