# Swift v1 rebuild: handoff

Theo (2026-12-26): if Claude Opus 5.6 hits its usage limit, do NOT wait for the reset. Hand the rest, sub-workers included, to Gemini Neon Medium (`gemini-4-neon-medium`, medium effort) and keep going.

## Where the work is (never push to tydb `main`: it autopublishes to TestFlight)
| Worktree in ~/estudio/projects | Branch | What |
|---|---|---|
| tydb-swift-v1 | feat/swift-v1 (pushed) | Integration branch and shared contract (Sources/Native/Model) |
| tydb-swift-engine | feat/swift-v1-engine (local) | Pager, playback, player controls, engine tests |
| tydb-swift-ui | feat/swift-v1-ui (local) | The two designs (faithful, native), Design picker, preview harness |
| tydb-web-api | estudio/native-feed-api (pushed, not deployed) | /api/feed, /api/feed/:id, /api/topics, /api/flag |

Commit any uncommitted edits in a worktree before touching it; never reset or delete them.
Read `git log` on each branch for the exact state. Research: ~/tydb-shots-export/swift-v1/research/.
Simulators: tyDB-Engine and tyDB-UI (address by name/UDID, never "booted").

## Remaining steps
1. Engine: all tests in Tests/NativeEngine*.swift green; gesture UI tests in UITests/NativeEngineUITests.swift (swipe in 3 directions, tap, double-tap, hold, scrub, mute).
2. UI: both designs finished, screenshots in ~/tydb-shots-export/swift-v1/ui/{faithful,native,side-by-side}/.
3. Merge engine, then ui, into feat/swift-v1. Run the whole tyDB scheme (existing widget/share/sharer-name tests included). Check a Release build has no fixture-* files.
4. Retake screenshots with the real engine for both designs, side by side with ui/web. Push feat/swift-v1.
5. Update the vault memory note, `estudio notify`, report. Theo picks the design. Main/TestFlight only after his choice and once the web branch is deployed.

## Rules that must hold
Audio and video from one AVPlayer; never two playing; a video starts when 25% of it (not of its page) is in frame, in every direction, and the previous one pauses in the same turn; mute is global and starts unmuted; immersive is the same pager. No secrets/.env, no real webhook, no production DB, no paid usage, no writes to ~/Developer/Design/ThankYouEpicDB.
