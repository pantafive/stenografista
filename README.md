# Stenografista

Free, open-source meeting notes for Mac: your calls recorded, transcribed with speaker labels and summarized on your Mac, with no bot in the call and no account.

It understands Russian and many other languages, recognizes people you have named when you talk to them again, and lets an AI agent read and correct your transcripts if you turn that on. Recordings and transcripts stay on your Mac as ordinary files.

**[Download for Mac](https://dl.stenografista.com/Stenografista.dmg)** (18 MB), or install with Homebrew:

```sh
brew install --cask pantafive/tap/stenografista
```

You need a Mac with Apple silicon (M1 or later) and macOS 14.2 or later.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-transcript-light.png">
  <img alt="The list of calls and the transcript of one of them, with a name and a time on every turn" src="https://stenografista.com/shot-transcript.png">
</picture>

## How it works

1. An app starts using the microphone: Zoom, Telegram, Discord, Google Meet in a browser. Stenografista asks whether to record. If you don't answer within 30 seconds, nothing is recorded.
2. During the call it keeps your voice and the other side on separate tracks. If you are talking and nothing comes from the other side for five minutes, it warns you.
3. After the call it writes a transcript with a speaker and a time on every turn, and a short summary by topic in the language of the call.

All calls are in one library. Search the transcripts, click a time to hear that moment, or transcribe a call again with another model. You can also start a recording yourself (⌘R) and import audio and video files you already have. Apps you never want to be asked about go to Settings › Excluded Apps.

The summary is written by a small model on your Mac. It can miss a point or turn a suggestion into a decision, so check what matters against the transcript.

## First start

- macOS asks for access to the microphone and to system audio. The second permission is how the app hears the other side of a call.
- The first transcription downloads the models, about 6 GB in total. After that recording, transcription and summaries work without internet. To have the models ready before a real call, import a short voice recording first.
- Transcription starts when about 2 GB of memory is free, a summary when about 5 GB is free. On a Mac with 8 GB a summary may wait until you close other apps. Summaries can be turned off.

## Before you record

Stenografista asks you before it records a call. It doesn't tell anyone else: there is no bot in the list of participants and no announcement, so the others know only if you tell them.

Whether you may record without asking depends on where you and they are. In the US, federal law and most states require the consent of one person on the call, and that can be you. [About eleven states](https://reporterscommittee.org/introduction-to-reporters-recording-guide), California and Florida among them, require everyone's consent. In Germany, recording someone's private words without permission is [a crime](https://www.gesetze-im-internet.de/englisch_stgb/englisch_stgb.html#p1939). When the people on a call are in different places, follow the stricter rule. Your employer may have rules too. This is not legal advice, and you are responsible for what you record.

If you aren't sure, ask at the start of the call: "Is it all right if I record this for my notes?"

## Languages

The windows and menus of the app are in English. How well it understands speech depends on the language and on the model you choose in Settings › Recognition:

| Model | Download | Languages |
| --- | --- | --- |
| Whisper Small, the default | 0.5 GB | 32 to choose from, or automatic detection |
| Whisper Large Turbo | 3.2 GB | the same, with fewer mistakes |
| Whisper Large v3 | 3.1 GB | the same, slower |
| Parakeet Ultra | 0.6 GB | 25 European languages, fast |
| GigaAM Multilingual v2 | 1.6 GB | 21 languages, fewest mistakes on Russian calls; needs a Mac with 16 GB of memory |

Words recognized wrongly, out of 100:

| | Whisper Small | Whisper Large | Parakeet Ultra |
| --- | ---: | ---: | ---: |
| English | 6 | 4 | 4 |
| Spanish | 6 | 3 | 3 |
| Portuguese | 7 | 4 | 4 |
| Italian | 10 | 3 | 2 |
| German | 10 | 5 | 4 |
| Russian | 11 | 5 | 5 |
| Japanese | 12* | 5* | – |
| Polish | 15 | 5 | 6 |
| French | 15 | 5 | 4 |
| Turkish | 16 | 7 | – |
| Indonesian | 16 | 6 | – |
| Dutch | 16 | 5 | 5 |
| Ukrainian | 19 | 6 | 5 |
| Korean | 20 | 3* | – |
| Chinese | 21* | 8* | – |
| Arabic | 31 | 10 | – |
| Hindi | 38 | 17 | – |
| Hebrew | 44 | 26 | – |

\* Counted in characters.

These are the results published by the authors of [Whisper Small](https://arxiv.org/abs/2212.04356), [Whisper Large v3](https://github.com/openai/whisper#available-models-and-languages) and [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) for [FLEURS](https://huggingface.co/datasets/google/fleurs), a set of short sentences read aloud. The app runs converted copies of the models, which can do slightly worse.

Calls are harder than reading aloud. On recorded meetings in English, Parakeet Ultra gets 10 words out of 100 wrong instead of 4. On Russian call-center recordings, the authors of GigaAM [measured](https://github.com/salute-developers/GigaAM/blob/main/evaluation.md) 6 wrong words for GigaAM, 21 for Parakeet Ultra and 26 for Whisper Large v3.

Outside English and Spanish it is worth switching from the default model. Settings recommends one for your language and the memory of your Mac.

## Who said what

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-speakers-light.png">
  <img alt="The list of speakers next to a transcript, with the time each of them spoke" src="https://stenografista.com/shot-speakers.png">
</picture>

The app tells the voices on the other side apart: Voice 1, Voice 2 and so on. Give a voice a name, and the app suggests that name when it hears the voice in a later recording, with a match percentage. You can reject a wrong suggestion. When more than eight people speak, several of them can end up under one label.

In Google Meet and Jitsi Meet, a browser extension for [Firefox](https://addons.mozilla.org/firefox/addon/stenografista/) and [Chrome](https://chromewebstore.google.com/detail/stenografista/pjpppaamamnpllpjlnligfhakaicdbnh) tells the app who is speaking and under what name, so the transcript has real names from the first call. The names go only to the app on the same Mac. The extension is optional.

## AI agents

<picture>
  <source media="(prefers-color-scheme: light)" srcset="https://stenografista.com/shot-mcp-light.png">
  <img alt="AI Agents settings" width="680" src="https://stenografista.com/shot-mcp.png">
</picture>

Claude Code, Claude Desktop, Codex and Cursor can search and read your recordings, transcribe a file and write corrections back. For example:

> Find yesterday's call about the new logo. Our product is called Stenografista, not Stenographer: fix that in the transcript, then write the summary again.

The app keeps the previous version of a corrected transcript or summary next to it. Transcribing a recording again keeps no copy of the old transcript and speakers, nor of the old summary when a new one follows.

Agents have no access until you turn it on in Settings › AI Agents. The connection works only on your Mac and needs a token created for your copy of the app. If the agent runs in the cloud, the text it reads goes to its provider. Other agents can connect as well: Settings has the address and the token of the local MCP server to copy.

## Files

Recordings are in `~/Library/Application Support/Stenografista/Recordings`, four files for each:

| File | Contents |
| --- | --- |
| `…_merged.m4a` | audio: your voice, the other side and both together as separate tracks |
| `…_transcript.srt` | transcript with speakers and times |
| `…_summary.md` | summary |
| `…_meta.yaml` | title, app, speakers, settings used |

Audio is deleted 30 days after the call if the transcript is ready; the texts stay. Change this in Settings › General › Delete audio.

To keep a recording, open it and click the lock next to the Share button, or right-click it in the list and choose Lock Recording. The app then keeps its audio, and the recording cannot be deleted until you unlock it. Transcribe Again and Summarize Again still replace its texts. The mark is an empty file `…_locked` next to the others.

## Privacy

Recording, transcription, speaker recognition, summaries and titles run on your Mac. There is no account, the app sends no usage statistics, and crash reports stay on your disk.

The app goes online for two things. It downloads a model from huggingface.co when that model is first needed, and it checks for updates at dl.stenografista.com and GitHub. The checks are counted per day by app version and country, without keeping addresses. You can turn them off in Settings.

To recognize people, the app stores a numeric description of each voice, also on your Mac. People › Forget Voice… stops it from recognizing that person.

## Build from source

Requires Xcode 26 or later and its Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).

```sh
make sign      # release build, .app bundle, code signature
make test      # unit tests
make install   # copy to /Applications and launch
```

Without a signing identity the bundle is signed ad hoc.

## Credits

| Model | Used for | Made by | License |
| --- | --- | --- | --- |
| [Whisper](https://github.com/openai/whisper) | speech recognition | OpenAI; Core ML version by [Argmax](https://huggingface.co/argmaxinc/whisperkit-coreml) | MIT |
| [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) | speech recognition | Moondream, from NVIDIA Parakeet; Core ML version by [Fluid Inference](https://huggingface.co/FluidInference/parakeet-ultra-coreml) | CC BY 4.0 |
| [GigaAM Multilingual v2](https://huggingface.co/ai-sage/GigaAM-Multilingual-v2) | speech recognition | Giga; [MLX version](https://huggingface.co/pantafive/gigaam-multilingual-v2-rnnt-mlx) | MIT |
| [Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization) | telling voices apart | NVIDIA; Core ML version by [Fluid Inference](https://huggingface.co/FluidInference/nemotron-3-diarization-coreml) | OpenMDW 1.1 |
| [WeSpeaker](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM) | recognizing a voice again | WeSpeaker and pyannote; Core ML version by [Fluid Inference](https://huggingface.co/FluidInference/speaker-diarization-coreml) | CC BY 4.0 |
| [pyannote segmentation 3.0](https://huggingface.co/pyannote/segmentation-3.0) | needed to run WeSpeaker | pyannote, CNRS; Core ML version by [Fluid Inference](https://huggingface.co/FluidInference/speaker-diarization-coreml) | MIT |
| [Silero VAD](https://github.com/snakers4/silero-vad) | finding speech | Silero; Core ML version by [Fluid Inference](https://huggingface.co/FluidInference/silero-vad-coreml) | MIT |
| [Gemma 4](https://huggingface.co/google/gemma-4-E4B-it) | summaries | Google | Apache 2.0 |
| [Qwen3 8B](https://huggingface.co/Qwen/Qwen3-8B) and [ForcedAligner](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) | summaries and word timing | Alibaba Cloud | Apache 2.0 |

The app is built on [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift), [MLX Swift](https://github.com/ml-explore/mlx-swift), [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm), [gigaam-swift](https://github.com/pantafive/gigaam-swift) and [Sparkle](https://github.com/sparkle-project/Sparkle) (MIT), and on [FluidAudio](https://github.com/FluidInference/FluidAudio), [speech-swift](https://github.com/soniqo/speech-swift), [swift-transformers](https://github.com/huggingface/swift-transformers) and [swift-huggingface](https://github.com/huggingface/swift-huggingface) (Apache 2.0).

## Questions and problems

[Open an issue](https://github.com/pantafive/stenografista/issues) or write to <info@stenografista.com>. Name your Mac, the version of macOS and the app the call was in. Please don't send recordings or transcripts.

## License

[MIT](LICENSE). The app is free and will stay free.

Made by [Mikhail Solomenik](https://github.com/pantafive).

[![Indexed on TensorBlock MCP Index](https://mcp-index.tensorblock.co/v1/servers/github-pantafive-stenografista-ebd7ae0e/badge.svg)](https://www.tensorblock.co/mcp/servers/github-pantafive-stenografista-ebd7ae0e)
