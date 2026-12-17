# Stenografista

[![Indexed on TensorBlock MCP Index](https://mcp-index.tensorblock.co/v1/servers/github-pantafive-stenografista-ebd7ae0e/badge.svg)](https://www.tensorblock.co/mcp/servers/github-pantafive-stenografista-ebd7ae0e)

A macOS app that records your calls and turns them into searchable transcripts and summaries on your Mac. It notices when a call starts in any app, asks before recording, keeps your voice and the other side on separate tracks, then transcribes, labels speakers and writes a summary with local models.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-transcript-light.png">
  <img alt="Recordings library with a transcript" src="https://stenografista.com/shot-transcript.png">
</picture>

## Install

- DMG: [Releases](https://github.com/pantafive/stenografista/releases/latest) or [stenografista.com](https://stenografista.com)
- Homebrew: `brew install --cask pantafive/tap/stenografista`

Requires macOS 14.2 or later on Apple Silicon. On first run macOS asks for Microphone and Audio Capture access.

## Features

### Recording

- Starts when any app takes the microphone: Zoom, Telegram, Discord, FaceTime, Google Meet in a browser and so on. By default it asks first; automatic start is an option.
- Records your microphone and the call's sound as separate tracks. System audio is taken only from the app that holds the call, so music or notifications from other apps stay out.
- Follows a microphone switch mid-call, such as plugging in headphones.
- Warns when you talk but nothing comes from the other side, and has a system audio test.
- Excluded apps never trigger a recording. Manual Start and Stop are available from the menu bar, the Dock menu and ⌘R.
- Imports existing audio and video files into the same library.

### Transcription

- Several local speech engines: Whisper (small, large-v3-turbo, large-v3), Parakeet for 25 European languages and GigaAM Multilingual v2 for Russian and 20 other languages.
- Automatic language detection or a fixed language.
- Re-transcribe any recording with another engine or language.

### Speakers

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-speakers-light.png">
  <img alt="Speakers sidebar" src="https://stenografista.com/shot-speakers.png">
</picture>

- Separates the other side into individual voices.
- A named voice is recognized in later recordings, with a confidence mark. A wrong match can be rejected.
- The sidebar shows each speaker's talking time and jumps to their first words.
- People you have named are listed apart from the other participants. Linking a participant to a person can be undone.

### Browser calls

- In Google Meet and Jitsi Meet, the [Stenografista extension](https://stenografista.com/extension/) for Firefox and Chrome tells the app who speaks and what each participant is called, so the transcript shows names instead of Voice 1 and Voice 2.
- After you link a call name to a person, earlier and later calls with that name show the person.
- Settings › Browser shows whether the extension is connected. Without it the app tells voices apart as before.

### Summaries

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-summary-light.png">
  <img alt="Summary of a recording" src="https://stenografista.com/shot-summary.png">
</picture>

- A local language model writes a summary organized by topic, in the language of the conversation, and a short title.
- The summary describes what was discussed and does not invent participants' names.

### Library

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-files-light.png">
  <img alt="Files of a recording" src="https://stenografista.com/shot-files.png">
</picture>

- Full-text search across all transcripts.
- Playback from any line of the transcript.
- Every recording is plain files in a folder you choose: multi-track M4A, SRT transcript, Markdown summary and YAML metadata.
- Optional automatic deletion of audio after a set period; text stays.

### AI agents (MCP)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-mcp-light.png">
  <img alt="MCP settings" src="https://stenografista.com/shot-mcp.png">
</picture>

- A local MCP server lets Claude Code, Claude Desktop, Codex, Cursor and other agents list, search and read recordings, re-transcribe them and write back corrected transcripts and summaries.
- Off by default. It listens only on this Mac and requires a per-install token. Settings can register it with Claude Code, Codex and Cursor, and add it to Claude Desktop as an extension.

## Privacy

Recording, transcription, speaker recognition and summarization run on your Mac. The network is used only for model downloads on first use and update checks. There is no account and no telemetry. The browser extension passes participant names only to the app on the same Mac. An AI agent you connect through MCP may send what it reads to its own AI provider.

## Build from source

Requires Xcode 26 or later and its Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).

```sh
make sign      # release build, .app bundle, code signature
make test      # unit tests
make install   # copy to /Applications and launch
```

Without a signing identity the bundle is signed ad hoc.
