# tyDB Share Extension Status

Updated: 2026-11-09

## Branch & Commits
- Branch: `main` (fast-forwarded from `feat/share-extension`), pushed to `origin/main` (`theo-schmit/tydb`)
- Commits:
  - `f0dee31`: Add iOS Share Extension, App Group queue, and pluggable ingest destination
  - `ec32f96`: Use shared team Keychain Access Group on device alongside Simulator App Group entitlements
- TestFlight build: **`20261109.175219`** (`VALID`, published to internal group **Estudio** and external group **Friends**)

## What Was Built
- **Share Extension (`tyDBShare` / `com.theoschmit.estudio.tydb.share`)**:
  - Accepts video, image, audio, GIF, file URL, web URL, and plain-text links from the iOS share sheet even when the host app is closed.
  - Copies shared media files into the shared queue (`group.com.theoschmit.estudio.tydb` + shared team Keychain Access Group `2894R4TKJ7.com.theoschmit.estudio.tydb` on device).
  - Automatically downloads direct media URLs (`.mp4`, `.mov`, `.gif`, `.jpg`, `.png`, `.webp`, CDN links, or URLs returning `image/*`, `video/*`, `audio/*` `Content-Type`) into the shared queue.
  - Schedules background `URLSession` uploads when the extension closes so large uploads continue out-of-process.
- **Pluggable Ingest Destination (`Sources/ShareQueue.swift`)**:
  - `DiscordWebhookDestination`: posts media files as `multipart/form-data` (`files[0]`) to a `/register`-ed Discord channel webhook so `server/bot.ts` ingests them into tyDB without modifying Marco's infrastructure.
  - `ResolverEndpointDestination`: posts social page links (`tiktok.com`, `instagram.com`, `x.com`, `reddit.com`, etc.) to an optional aipc link-resolver endpoint; until configured, social page links are safely persisted in the queue with status `Needs link resolver` (`needsResolver`).
- **In-App Queue & Destination Settings (`Sources/App.swift`)**:
  - Floating queue button (`shareQueueButton`) with pending item badge count on the main screen.
  - `ShareQueueSheet` displaying item statuses (`Queued`, `Downloading…`, `Uploading…`, `Waiting for destination`, `Needs link resolver`, `Uploaded`, `Failed`), swipe-to-delete, `Retry All`, `Clear Uploaded Items`, and fields for **Discord Webhook URL** and **Social Link Resolver URL**.
- **Autopublish (`autopublish.sh`)**:
  - Added `ShareExtension` and `Config` to `WRAPPER` watch paths.
  - Fixed the 5-minute `FAIL git fetch of theo-schmit/tydb failed` spam (caused by `Could not resolve host: github.com` in `tydb-autopublish.launchd.log` while the Mac was offline/waking) so `autopublish.sh` retries once and logs `skip:` quietly instead of failing and notifying when offline.

## Verification
- Verified all 6 tests in `tyDBUITests` (`testExternalLinkOpensSafari`, `testFeedNavigation`, `testOfflineScreen`, `testPullToRefresh`, `testShareQueueAndDestinationLogic`, `testShareQueueUI`) pass in iOS Simulator (`iPhone 17 Pro`).
- Confirmed TestFlight build `20261109.175219` archived, uploaded, processed (`VALID`), and published to `Estudio` and `Friends`.

## Remaining Theo / Marco Inputs
1. **Discord Webhook URL (Theo)**: Paste a Discord webhook URL for a channel watched by the tyDB bot (`/register`-ed channel) into **Share Queue -> Ingest Destination -> Discord Webhook URL** in the tyDB app. All queued media files and direct media URLs will immediately upload and ingest.
2. **Social Page Link Resolver on aipc (Theo/Marco)**: Bare social page links (TikTok, Instagram, X, Reddit) cannot be ingested by the Discord bot directly because `server/bot.ts` ignores messages with `attachments.size === 0` and `POST /api/process_file` is neither public nor a page-link downloader. They stay queued under `Needs link resolver`; if Marco adds a `yt-dlp` resolver endpoint on aipc, paste its URL into **Social Link Resolver URL** in the app to process them.

## 2026-11-22: App Group on device (blocked)
Adding `com.apple.security.application-groups` to the device entitlements fails archiving: the automatic provisioning
profiles ("iOS Team Provisioning Profile: ...tydb" and "...tydb.share") don't include group.com.theoschmit.estudio.tydb, and
the ASC API key cannot create/assign App Groups. To do it: sign in to developer.apple.com in the estudio browser,
Identifiers > App Groups > register `group.com.theoschmit.estudio.tydb`, then enable App Groups (with that group) on both
App IDs `com.theoschmit.estudio.tydb` and `.tydb.share`, then re-add the entitlement (see commit aa544b2) and ship.
Until then devices share only queue metadata (and files <= 2 MB) through the keychain group.
