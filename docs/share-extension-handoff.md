# tyDB share-sheet handoff

Written 2026-11-08 around 2:21pm America/Los_Angeles for a direct Antigravity run.

## Task

Theo asked: add a TestFlight share-sheet action that can take any media file or social-media link, download it, and add it to the tyDB library for processing. It must work even if the app is not open. He thinks the aipc would need some processing for this.

At 2:21pm PT he said to pass the whole task to Antigravity, including the push. If the work verifies, merge and push to `main` on `theo-schmit/tydb`. A wrapper-code push to `main` will auto-publish a new TestFlight build; that upload is approved. Do not also run `estudio ship` unless autopublish is paused, so the same commit is not uploaded twice.

If you hit a Theo-only input (for example a Discord webhook URL or a decision to ask Marco), stop there, leave a clear status in this file or `docs/share-extension-status.md`, and do not invent the missing secret or contact Marco.

## What to build

Work only in `~/estudio/projects/tydb` (bundle `com.theoschmit.estudio.tydb`).

1. An iOS Share Extension that accepts files, images, video, and URLs. It must work when the host app is closed. Hand off via an App Group shared container and a background upload or queue. Suggested bundle ID: `com.theoschmit.estudio.tydb.share`.
2. App-side queue and processing UI so Theo can see queued, uploading, failed, and waiting-for-destination items.
3. A pluggable ingest-destination interface. Do not hardcode a webhook or API secret. Do not read `~/estudio/secrets/*`, `asc.env`, AuthKey files, or webhook URLs from disk.

A read-only reference for XcodeGen share-extension shape (do not edit that repo): `~/Desktop/Design/Wikicast` target `WikicastShare`.

Start on a feature branch. After simulator verification, merge to `main` and push `theo-schmit/tydb` only.

## Discovery already done (verify anything you rely on; do not treat old notes as live aipc state)

Library ingest today, from code on `origin/main` of the local clone `~/Desktop/Design/ThankYouEpicDB` (commit `f1d7ef3`, 2026-11-04, and `git ls-remote origin refs/heads/main` matched that SHA on 2026-11-08). The Cursor GitHub app cannot see `minco3/ThankYouEpicDB` (private / not granted). The local working tree is 38 commits behind that origin/main; read `origin/main` or inspect without modifying the clone. Do not commit, push, fetch-to-change-workflow, or otherwise edit Marco's repo.

1. Discord bot (`server/bot.ts` on origin/main): attachments in a `/register`ed channel are ingested. `MessageCreate` returns immediately when `message.attachments.size === 0`, so text-only or bare-link messages are ignored. `/register`, `/unregister`, and `/sync` manage subscriptions stored in `subscribed_channels`. `processMessages()` downloads each attachment via `ingestFiles(..., "discord")`.
2. Backend HTTP (`server/server.ts`): unauthenticated `POST /api/process_file` with JSON `{ file_url, file_name? }` calls `ingestFiles(..., "web")`. It only accepts a direct file URL, not a page link. `next.config.ts` on origin/main does not rewrite `/api/process_file` to that backend (only `/api/gallery/:path*` plus review/notfunny frontend rewrites).
3. Live public site `https://memes.marcomiralles.com/` (fetched 2026-11-08): homepage is a read-only meme feed. `POST /api/process_file` returned HTTP 404 (Next.js HTML 404). The homepage HTML had no `process_file` string; visible "upload" text was "date uploaded". JS chunk URLs returned 403 without a browser user-agent, so treat the 404 as the public-API evidence.
4. README on origin/main: "Archives media posted to Discord" and documents `POST /api/process_file` for web ingestion. Obsidian note `ThankYouEpic DB.md` (ideas, not live infra): "Right now everything enters through the Discord bot; there's no way to get a folder of saved memes in." Desired later: import from URL/paste (Twitter, TikTok, Reddit, or direct-media).
5. After ingest, `server/media.ts` `ingestFiles()` inserts Postgres rows and downloads; workers then run Gemini analysis, Shazam, Typesense sync, and download retries (`CLAUDE.md` / README). That processing already exists once a file is in the pipeline.
6. Instagram bridge (`services/instagram`, memory note `project-epicdb-instagram-bridge`): a separate aipc service that reposts Instagram DM media into a subscribed Discord channel via a webhook, after which the bot ingests attachments. Do not infer that this service is running today. Do not print webhook URLs.
7. No `yt-dlp` / page-link resolver exists in origin/main (search hit only `process_file` in README and `server/server.ts`).

Earlier plan from idle Claude worker `7905cfee` (2026-11-07, recorded in `~/estudio/run/workers/7905cfee-5064-4f57-8830-d35ce0fbc984.out` and `~/.claude/projects/.../memory/project-tydb-ios-wrapper.md`):

- Step 1 without changing Marco's infra: the share extension sends shared photos/videos and direct media-file URLs to a Discord webhook on a channel the bot already watches. Needs a webhook URL (probably created by whoever runs the Discord server), a chosen channel, and files within Discord's upload limit.
- Step 2 needs Marco: TikTok/X/Reddit page links need a new yt-dlp-style resolver, naturally beside the Instagram bridge on aipc. Do not contact Marco. Do not build or deploy that resolver yourself.

The iOS wrapper itself (`Sources/App.swift`) is a thin WKWebView of `https://memes.marcomiralles.com/` with no share extension yet. Current branch when this note was written: `main` matching `origin/main` at `3f73f52` (autopublish script; last wrapper-code commit `3fe4e25`). Autopublish (`~/estudio/projects/tydb/autopublish.sh`, launchd `com.estudio.tydb-autopublish`, every 5 minutes) builds only when `Sources/`, `Resources/`, `project.yml`, or `Info.plist` change on `main` since `.autopublish/last-sha`. Pause file: `.autopublish/paused`.

## What the extension can do without Marco

- Accept shares while the app is closed, copy them into an App Group container, and queue background work.
- Upload local files and direct media-file URLs through a pluggable destination once configured (Discord webhook is the existing authenticated ingest path; `POST /api/process_file` is not publicly reachable and has no auth, so do not call it from a phone).
- Show queue status in the app.
- Queue social page links and mark them as needing a resolver; do not pretend they were ingested.

Do not change Marco's repo, aipc, Actions, secrets, or webhooks. Do not contact Marco. Do not submit to the App Store (production). Do not use Mac Chrome (Wikitone has it reserved). Do not start estudio worker `7905cfee` or any other writer.

## Remaining Theo/Marco decisions

- Discord webhook URL and which watched channel to post into. Implement the destination behind the interface; do not invent or scrape the URL.
- Whether Theo wants to ask Marco for a yt-dlp (or similar) link resolver on aipc.

## Verification and git

- Verify in the iOS Simulator (`xcodebuild test` / existing UI tests, plus whatever you add). Share-extension UI tests may be limited; at least build the extension target and cover queue/destination logic.
- Feature branch first. Merge to `main` and `git push` `theo-schmit/tydb` only after that verification succeeds.
- Do not push if the feature cannot work without a Theo-only secret you do not have. In that case leave the branch unpushed or unmerged if `main` would ship a broken share sheet, write the exact ask, and stop.
- Never interpolate secrets into commands or logs.

## When finished or blocked

Write `docs/share-extension-status.md` with: branch, commits, what was verified, whether you pushed `main`, and any Theo/Marco ask. You may also run `~/estudio/bin/estudio notify` with a short non-secret summary.

## Launch attempt (2026-11-08, about 2:24pm America/Los_Angeles)

Started with: `agy --model gemini-4-argon-medium --mode accept-edits --print` (agy 1.5.3, no `--dangerously-skip-permissions`).

Verified running model from the session init event and the assistant's own first sentence: Gemini 4 Argon (Medium), id `gemini-4-argon-medium`. Conversation `86d0fb4d-c357-4bca-8408-aeabc452363d`. Workspace `/Users/theo/estudio/projects/tydb`. `permission_mode` was `request-review`.

It read this handoff file, then tried to read a skill file outside the repo. Print mode soft-denied that read and ended the turn with `denied_actions` even though the result status was SUCCESS. It is not left running. The same print-mode review path would also block later `run_command` calls (git, xcodebuild) because no project permission grants are installed for this workspace.
