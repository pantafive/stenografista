# Stenografista Speakers

Firefox extension (140+) that tells Stenografista who speaks in a browser call. It reads the participants the call
service shows and the audio level of every remote participant, builds a "who spoke when" timeline and hands it to the
app on the same Mac. The app uses the timeline to name transcript speakers; without the extension it works as before.

Supported: Google Meet (names and per-person audio), Jitsi Meet (names from the page).

Install: [addons.mozilla.org/firefox/addon/stenografista](https://addons.mozilla.org/firefox/addon/stenografista/).
Privacy: [PRIVACY.md](PRIVACY.md).

## How it connects

Stenografista registers a native messaging host with Firefox on launch. Firefox starts a small helper inside
`Stenografista.app` for this extension only, and the helper passes messages over a local socket that only the same
signed app may open. The helper never starts the app; while the app is not running, the extension waits. No network
port is involved.

The toolbar icon turns pink in a call with remote audio. The badge shows the number of named speakers, `?` when someone
spoke without a name and `!` when the app is not reachable.

## Develop

Load the extension from `about:debugging#/runtime/this-firefox` → Load Temporary Add-on →
`BrowserExtension/src/manifest.json`, with Stenografista running.

```bash
node --test BrowserExtension/test/
node BrowserExtension/test/firefox.mjs
```

The second command needs the installed app running. It installs the extension into headless Firefox, runs three
synthetic speakers over a local WebRTC loopback and checks in the app log that the extension connected and the timeline
arrived. `STENO_IDLE_SECONDS=120` also checks that the link survives that long without a call.

`amo-metadata.json` holds the catalog listing texts.
