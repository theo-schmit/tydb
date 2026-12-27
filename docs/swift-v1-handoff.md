# Swift v1 handoff (2026-12-27, after the usability audit)

- Branch `feat/swift-v1`, internal TestFlight only. Never merge to main or add to External Friends without Theo.
- Design: Faithful, everywhere. Header row sits flush under the safe area (pill midY 77 on iPhone 17), about 5 pt
  higher than the web shell. `NativeAuditUITests.testHeaderPositionAndTouchTargets` guards it.
- The website (`feed-client.tsx`) is the spec: search opens a lane to the right, "random" goes home, start-screen
  topics open a new spine.
- Tests: `tyDBTests` (unit + real-engine playback), `NativeAuditUITests` (every control), `NativeEngineUITests`,
  `NativeUIChromeTests`, `tyDBUITests` (web shell). `TEST_RUNNER_TYDB_LIVE=1` enables `testLiveFeed`: read-only on the
  server, saves one item to the simulator's Photos.
- If simulator videos say `playing=1` while `t` stays 0.00, check the Mac first: `afplay` on a system sound. When the
  Mac's audio is hung nothing with a sound track advances. `clock=` in the debug label (asked rate / real rate) shows it.
- Not built: the website's grid view and auto-scroll toggle. The "…" menu takes their place in the header.
