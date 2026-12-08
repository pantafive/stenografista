# Stenografista browser extension

Firefox (140+) and Chrome extension that tells Stenografista who speaks in a browser call. It reads the participants
the call service shows and the audio level of every remote participant, builds a "who spoke when" timeline and hands
it to the app on the same Mac. The app uses the timeline to name transcript speakers; without the extension it works
as before.

Supported: Google Meet (names and per-person audio), Jitsi Meet (names from the page).

Install: [stenografista.com/extension](https://stenografista.com/extension/).
Privacy: [PRIVACY.md](PRIVACY.md).

## How it connects

Stenografista registers a native messaging host with Firefox and Chrome on launch. The browser starts a small helper
inside `Stenografista.app` for this extension only, and the helper passes messages over a local socket that only the
same signed app may open. The helper never starts the app; while the app is not running, the extension waits. No network
port is involved.

The toolbar icon turns pink in a call with remote audio. The badge shows the number of named speakers, `?` when someone
spoke without a name and `!` when the app is not reachable.

## Layout

`src/` holds the code both browsers run. `manifests/base.json` is the shared manifest; `firefox.json` and `chrome.json`
add what only that browser reads: the background script form, the Firefox add-on ID and data consent, the Chrome
Web Store item's public key. `build.mjs` merges them into one package per browser.

## Develop

```bash
node BrowserExtension/build.mjs
```

This writes `dist/firefox` and `dist/chrome`, ready to load, and the store packages next to them.

Firefox: `about:debugging#/runtime/this-firefox` → Load Temporary Add-on → `BrowserExtension/dist/firefox/manifest.json`.
Chrome: `chrome://extensions` → Developer mode → Load unpacked → `BrowserExtension/dist/chrome`. The key gives it
the store item's ID, so the app accepts it like the store version. Rebuild after each change and reload the extension. Keep
Stenografista running.

```bash
node --test BrowserExtension/test/*.test.*
node BrowserExtension/test/firefox.mjs
CHROME="/path/to/Google Chrome for Testing" node BrowserExtension/test/chrome.mjs
```

The unit tests also check that each manifest names only files that exist and that the Chrome key matches an ID the app
allows. The browser tests need the installed app running and refuse to start while it records, since the test call would
land in that recording. Each installs the extension into a headless browser, runs three synthetic speakers over a local
WebRTC loopback and checks in the app log that the extension connected and the timeline arrived. The app logs the
timeline once a minute at most, so leave a minute between runs. `STENO_IDLE_SECONDS=120` also checks that the link
survives that long without a call. The Chrome test writes its host manifest into a temporary profile; branded
Chrome no longer loads unpacked extensions from the command line. It also covers Meet in Chrome taking the audio
through encoded streams (`?encoded`).

## Release

1. Raise `version` in `manifests/base.json`.
2. `node BrowserExtension/build.mjs`, `npx web-ext lint --source-dir BrowserExtension/dist/firefox` and the browser
   tests above.
3. Upload `dist/stenografista-<version>-firefox.zip` to Firefox Add-ons and `dist/stenografista-<version>-chrome.zip`
   to the Chrome Web Store. Firefox asks for source code: answer «No», the package is the source. The Chrome package
   leaves the key out, since the store rejects it.

Listing texts: `amo-metadata.json` (Firefox) and `chrome-web-store.json` (Chrome). The app accepts the Chrome
extension only by the IDs in `chromeExtensionIDs` (`BrowserBridgeKit`); a new store item needs its ID there and an app
release.
