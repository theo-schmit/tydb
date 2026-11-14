# Save → Photos (native download)

The card's Save link (`a[download]`, target=_blank to the media CDN) is intercepted in the wrapper:

- `SaveBridge` injects a click-capture user script; it `preventDefault`s the anchor (the site's own check-mark confirmation still runs) and posts `{url, name, hint}` to the `tydbSave` message handler. Fallback: any navigation to a `?download=1` URL is cancelled and downloaded natively.
- `SaveManager` is a serial queue. One download at a time on a background `URLSession` (device); each saves to Photos via add-only `PHAssetCreationRequest` (images and videos), then the row lingers 3 s and clears. Permission denied → orange "Allow Photos" row opening Settings; failures → red "Retry" row (tap).
- `SaveOverlay` — top glass pills (thumbnail · bar · %, → check), stacked. iOS 26 `glassEffect`, material fallback below.
- `LiveActivity/` widget extension — Lock Screen + Dynamic Island; the app starts/updates one activity for the queue.
- Web side needed no change. No `web.patch`.

Screenshots: `overlay-single|stack|done|fail.png` (frozen demo states, `-tydbDemoSave <kind>`), `overlay-real-done.png` (a real download from the CDN, saved to the simulator's Photos), `live-activity-island.png` (compact Dynamic Island, 64%), `live-activity-app.png`.
Not captured: Lock Screen / expanded island (the simulator can't be locked or long-pressed from the CLI). Not exercised: background-URLSession on a real device (the simulator uses a default session because its transfer daemon stalls at 0%).
