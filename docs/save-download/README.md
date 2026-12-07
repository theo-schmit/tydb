# Save → Photos (native download)

The card's Save link (`a[download]`, target=_blank to the media CDN) is intercepted in the wrapper:

- `SaveBridge` injects a click-capture user script; it `preventDefault`s the anchor (the site's own check-mark confirmation still runs) and posts `{url, name}` to the `tydbSave` message handler. A hold counts as a tap. Link previews are off: holding Save used to open the file in a browser through one. Any main-frame navigation to the media CDN, a media file extension or a `?download=1` URL is cancelled and saved instead, as is a response that turns out to be `image/*` or `video/*`.
- `SaveManager` is a serial queue. One download at a time on a background `URLSession` (device); each goes to Photos through add-only `PHAssetCreationRequest`, as a video or a photo, **dated when it was saved** rather than by the date inside the file. Jobs stay until the batch has settled, then clear (2 s, or 6 s when something needs a tap).
- Photos access: the first Save shows the iOS prompt. Settings → tyDB only lists Photos once that prompt has been answered, so "Allow Photos" re-asks while it hasn't been and opens Settings after a real "Don't Allow". iOS ends the app when the switch is changed, so Save is tapped again after that.
- `SaveOverlay` is one top-centre glass pill for the whole batch: kind icon in a progress ring (a spinning arc when the size is unknown), "Downloading 2 of 3" → "Saving…" → "Saved", or "Couldn't save · Retry". iOS 26 `glassEffect`, material below. It takes touches only when there is something to tap.
- `LiveActivity/` widget extension: Lock Screen + Dynamic Island; the app starts/updates one activity for the queue.

`-tydbDemoSave <kind>` freezes a state for screenshots; with one or more comma-separated URLs it really downloads them.

Screenshots: `pill-downloading.png`, `pill-saved.png`, `live-activity-island.png`, `live-activity-app.png`.
Not exercised: the background URLSession on a real device (the simulator uses a default session because its transfer daemon stalls at 0%).

The app contains no in-app browser. If Save opens one (X, address bar, compass), that is the site's **Home Screen web app**, which has the same icon: iOS opens its links to other hosts in `SafariViewService`. Since ThankYouEpicDB `f89bf4d` Download is a same-origin attachment link (`/api/download/<id>/<file>?name=<title>`): browsers save the file directly, iOS Safari after its own one-tap prompt. The Home Screen version still gets an iOS file sheet (Open in… → Save Video / Save to Files), however the download is started. This app catches the link by its `download` attribute, or its file extension, and saves to Photos.

The `testLiveTap…` and `…Saves` UI tests tap the live site and read the result back from the Photos library with `PHAsset`.
