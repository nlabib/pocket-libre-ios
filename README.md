# Pocket Pal

Pocket Pal is a native SwiftUI app for the Pocket AI recorder (`PKT01`). It replaces the
vendor app and its subscription. It talks to the Pocket over Bluetooth, the
same way the desktop [pocket-libre](https://github.com/shahcolate/pocket-libre)
tool does. Then it transcribes, labels speakers and summarizes **on the iPhone**:

- **Transcription:** Apple's on-device speech model (SpeechAnalyzer /
  SpeechTranscriber, the model behind Notes and Voice Memos). For
  conversations that mix **English and Bangla**, which Apple's model doesn't
  support, two open Whisper models run on the iPhone's GPU instead, and the
  Bangla is spelled in English letters ("aapni kemon achen?").
- **People:** a small voice model tells speakers apart by how they sound. Name
  someone once and the app recognizes them in your other recordings. Their
  voices are in the People tab, on this iPhone only.
- **Summaries, action items, questions:** your choice of
  - **Apple Intelligence**, the on-device Foundation Model, with nothing to download, or
  - **a downloaded model**: Gemma 4 E4B, which also works while the iPhone is
    locked, Qwen3.5 4B, or smaller ones for older iPhones (0.7–3.5 GB). It's
    downloaded once from Hugging Face, then works offline.

For each recording you get a summary, checkable action items, a mind map,
a transcript you can search and correct, with everyone's name on it and lines you can
tap to jump to that moment, and a chat to ask questions about it.

Both models go through the same Foundation Models `LanguageModelSession` API.
Downloaded models plug in through the adapters of LiteRT-LM (Gemma) and mlx-swift-lm,
so you can switch in Settings without anything else changing.

Nothing is uploaded anywhere. The only network traffic is the one-time
downloads of the speech and speaker models and the summary model (if you pick one).

## Get started

**[docs/SETUP.md](docs/SETUP.md)** is the full step-by-step guide: requirements,
building in Xcode, signing with a free or paid Apple account, first launch,
pairing your recorder, and shipping to TestFlight.

The short version: you need a Mac with Xcode 27, an iPhone on iOS 27, and a
Pocket recorder.

```bash
git clone <this repository's URL> pocket-pal
open pocket-pal/PocketLibre.xcodeproj
```

Pick your team under **Signing & Capabilities** and press **Run**. With a
free Apple account, first delete the two paid-only capabilities (Increased
Memory Limit and Hotspot Configuration).

## Your files are safe across reinstalls

The app keeps **no database**. Every result is a plain file in the folder you
picked, in the same layout as the desktop tool:

```
<folder>/2026-12-17/20261217143216.mp3            the recording
<folder>/2026-12-17/20261217143216_transcript.txt  [MM:SS] Speaker: text
<folder>/2026-12-17/20261217143216_summary.md      summary + full transcript
<folder>/2026-12-17/20261217143216_entities.json   people, topics, action items
<folder>/2026-12-17/20261217143216.pocket.json     segment timings + title (app only)
<folder>/2026-12-17/.downloads.json                verified download sizes
```

Because the folder lives outside the app, deleting or reinstalling the app
doesn't touch it. After a reinstall, pick the same folder and the whole library
comes back. The format matches the desktop tool, so you can point
`pocket-libre web` at the same iCloud Drive folder on a computer.

If you never pick a folder, files go to **On My iPhone › Pocket Pal**. That
folder is deleted along with the app, which is why step 1 matters.

The session key is kept in the iPhone's Keychain, not in the folder, because
its first 8 characters are also the Pocket's WiFi password. Keychain entries
usually survive a reinstall; if one doesn't, paste the key again.

## Free vs paid account

| | Free (Personal Team) | Paid ($99/yr) |
|---|---|---|
| Bluetooth download, transcribe, summarize, chat | Yes | Yes |
| Files kept across reinstalls (picked folder) | Yes | Yes |
| App keeps launching | **7 days**, then press Run in Xcode again (your files and settings stay) | 1 year, or TestFlight |
| Fast WiFi transfer (~1 MB/s instead of tens of KB/s) | No | Yes |
| More memory headroom for models (Increased Memory Limit) | No | Yes |
| Telling speakers apart quickly while the iPhone is locked (Background Inference) | No | Yes |
| TestFlight / App Store | No | Yes ([guide](docs/SETUP.md#7-testflight-paid-account)) |

**WiFi transfer (paid account):** the project already asks for the Hotspot
Configuration capability. Turn on **Settings › Pocket › Use the Pocket's
WiFi for long recordings** in the app. Recordings of two minutes or more then go over the
Pocket's hidden access point. If anything fails, the app falls back to Bluetooth.

## How it works

| File | What it does |
|---|---|
| `Device/PocketProtocol.swift` | UUIDs, `APP&`/`MCU&` message parsing, listing completeness check, the firmware 1.8.9 duplicate-packet fix |
| `Device/PocketBLE.swift` | CoreBluetooth link: scan for `PKT01…`, connect, write commands, log replies, collect audio |
| `Device/PocketDevice.swift` | Login, status, listing, verified downloads with retries, safe deletion, pairing, setting the clock to UTC |
| `Device/WiFiTransfer.swift` | Access point, `NEHotspotConfiguration` join, TCP 192.168.200.1:8475 transfer |
| `Storage/Library.swift` | Picked-folder bookmark, desktop-compatible layout, `.downloads.json`, search |
| `AI/Transcriber.swift` | SpeechAnalyzer file transcription, split into timed sentences |
| `Speech/MixedTranscriber.swift` | The English + Bangla pipeline: skip silence, transcribe, improve the English, romanize |
| `Speech/WhisperEngine.swift` | whisper.cpp wrapper: transcription of one piece of audio |
| `Speech/VoiceAnalyzer.swift`, `VoiceprintModel.swift` | Finds the speech (Silero) and takes voiceprints of it (CAM++, run with ggml) |
| `Speech/SpeakerModel.swift`, `SpeakerActivity.swift` | Hears who talks when (Nemotron 3 Diarization on the Neural Engine) |
| `Speech/SpeakerGrouping.swift` | Combines that with the voiceprints into people and turns |
| `People/` | Known people, matching voices to them, naming and correcting speakers |
| `Speech/SpeechModelStore.swift`, `ModelConverter.swift` | Downloads the models, converts the Bangla one to a compact format on the phone, checks both by SHA-256 |
| `Speech/TranscriptMerger.swift` | Keeps one model's Bangla and the other's English |
| `Speech/Banglish.swift`, `BanglishLexicon.swift` | Bangla script to English letters |
| `MindMap/` | Mind map model, clean-up and layout |
| `AI/AIEngine.swift`, `LiteRTFile.swift` | Apple's model or a downloaded one, model download, sessions, where each may run |
| `App/BackgroundWork.swift` | The time iOS gives for work off screen |
| `AI/Analysis.swift` | Summary prompts (from the desktop tool), long-recording chunking, `@Generable` insight and mind map extraction |
| `AI/Processor.swift` | The processing queue and the per-recording chat |

The Bluetooth logic is a direct port of pocket-libre's tested Python. Message
splitting, listing completeness and the duplicate-packet filter were checked
against its own test vectors.

**Long recordings.** Apple's on-device model has a context window of about 8K
tokens, roughly 20 minutes of conversation. Longer recordings are summarized
part by part, and the parts are then combined. The Hugging Face models take
much more per request, so long meetings come out more coherent with them.

## English and Bangla

Choose **Settings › Language › English + Bangla (Banglish)** and
download the speech models (2.1 GB once, 1.1 GB kept). Then, per recording:

1. A small voice detector (Silero) finds where people talk. Silence is skipped.
2. [whisper-medium-bn-en-cs](https://huggingface.co/kayees/whisper-medium-bn-en-cs),
   trained on casual Bangladeshi speech, writes each piece in both languages.
3. Pieces that are mostly English are heard again by Whisper large-v3-turbo,
   which spells English better. Its English replaces the first model's; the
   Bangla is kept.
4. Bangla script becomes Banglish. Long-press a line to copy it in Bangla script.

Summaries and mind maps of mixed conversations are written in English.

## Voices

1. [Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization)
   (95 MB, downloaded once) hears who talks when, for up to eight people.
2. [CAM++](https://github.com/modelscope/3D-Speaker) turns every 1.5 seconds of
   speech into a voiceprint: 192 numbers that come out alike for the same
   person. They join pieces of one voice, and stand in for the first step if
   its model couldn't be downloaded yet. The transcript starts a new line where
   the speaker changes.
3. Speakers who sound like someone in the People tab get that name. If it's
   close but not certain, the app asks.
4. The rest are "Speaker 1", "Speaker 2". Tap one to say who it is. The app
   learns the voice and looks for it in your other recordings.

If the app hears too many or too few people, set the number under **⋯ › How
many people?**, or choose **Listen again** there for a recording from an older version. To move a single line, tap its speaker and choose **Only this line**.

Voiceprints can identify a person, so they are kept in the app's private
storage, not in the recordings folder, and are left out of iCloud backups. They
are deleted with the app. Ask people before you save their voice.

## Limitations worth knowing

- **Voices can be mixed up**, mostly in short replies, when people talk over
  each other, or far from the recorder. In tests on eight ten-minute stretches of
  real Bangla conversation, with two to ten people talking, 82% of the talking
  time went to the right person.
- **iOS decides when apps work off screen.** Work that starts while the app is
  open carries on after you leave. A recording that comes in while the app is
  closed waits until you open the app, or until the iPhone is idle and charging.
- **Work off screen is slower,** because iOS doesn't let iPhone apps use the
  graphics chip there. Apple Intelligence and Gemma still finish the summary;
  the other downloaded models wait until the app is open.
- **New recordings download by themselves** when the Pocket is near, also in the
  background, but only over Bluetooth: joining the Pocket's WiFi needs the app open.
- **Swiping the app away** in the app switcher stops all background work until
  you open it again.
- **Apple's model may decline some content** because of its safety
  guardrails. The app says so; switch to a downloaded model.
- WiFi transfer has only been confirmed on firmware 1.7 and 1.8 (by the
  desktop project).

## Troubleshooting

- **"No Pocket found":** wake it with the button, force-quit the vendor app,
  and keep it close. The Pocket stops advertising while anything is connected.
- **"The Pocket refused the session key":** the key is per vendor account,
  or, if you paired here, the one saved on this iPhone. A hardware reset clears it.
- **Model download stalls:** stay on WiFi and keep the app open. Models
  are 0.7–3.5 GB.
- **"Developer App Certificate is not trusted":** on the iPhone, Settings ›
  General › VPN & Device Management › your Apple ID › Trust.

## Credits

Pocket Pal stands on **[pocket-libre](https://github.com/shahcolate/pocket-libre)
by Shah Baig**. That project reverse-engineered the Pocket recorder's Bluetooth
and WiFi protocol, documented it in
[PROTOCOL.md](https://github.com/shahcolate/pocket-libre/blob/main/PROTOCOL.md),
and built the desktop tool (Python, Whisper, Claude or local models) that
first freed the recorder from the vendor's cloud. Without that work, this
app wouldn't exist.

### What came from pocket-libre

- The Bluetooth command protocol (`APP&` / `MCU&`), pairing, listing and
  deletion, ported from Python to Swift and CoreBluetooth
- The verified-download rules and the firmware 1.8.9 duplicate-packet fix,
  checked against pocket-libre's own test cases
- The WiFi access-point transfer sequence
- The summary prompts and the on-disk file layout (`.downloads.json`,
  `_transcript.txt`, `_summary.md`, `_entities.json`, `_mind_map.json`), so the
  two tools can share one folder

### What Pocket Pal adds

- A native iPhone app (SwiftUI) instead of a desktop tool
- On-device transcription with Apple's SpeechAnalyzer instead of Whisper on a computer
- Summaries, action items, mind maps and Q&A from either
  Apple's on-device Foundation Model or an open model running on the
  phone, both behind the same Foundation Models API
- Long-recording handling: summarizing part by part to fit small context windows
- Storage built for reinstalls: plain files in a folder you pick, with no
  database and nothing in the cloud
- Recognizing people by voice, on the phone
- An interactive mind map view, an action-item checklist, transcript search with tap-to-seek, and a first-run setup flow
- Memory checks so large models fail politely instead of crashing the app
- A privacy manifest and TestFlight-ready project settings

### Speech models

- [kayees/whisper-medium-bn-en-cs](https://huggingface.co/kayees/whisper-medium-bn-en-cs)
  (Apache 2.0), downloaded from its authors. The app only includes its word
  list and layout, in `Speech/Resources`.
- [OpenAI Whisper](https://github.com/openai/whisper) large-v3-turbo and
  [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT)
- [Silero VAD](https://github.com/snakers4/silero-vad) (MIT), included in the app
- [CAM++](https://github.com/modelscope/3D-Speaker) speaker model
  (`speech_campplus_sv_zh_en_16k-common_advanced`, Apache 2.0) by the
  3D-Speaker project, converted to half precision and included in the app
- [Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization) by
  NVIDIA (OpenMDW 1.1), in the
  [Core ML version](https://huggingface.co/FluidInference/nemotron-3-diarization-coreml) by
  Fluid Inference, run with [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0)

### Summary models

- [Gemma 4 E4B](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm) by
  Google (Apache 2.0), run with [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) (Apache 2.0)
- The others run with [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) (MIT)

## License

MIT, see [LICENSE](LICENSE). The portions adapted from pocket-libre are MIT
too, with its copyright notice kept in the LICENSE file.

Not affiliated with or endorsed by the maker of the Pocket recorder.
