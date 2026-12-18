# Pocket Pal

Pocket Pal is a native SwiftUI app for the Pocket AI recorder (`PKT01`). It replaces the
vendor app and its subscription. It talks to the Pocket over Bluetooth, the
same way the desktop [pocket-libre](https://github.com/shahcolate/pocket-libre)
tool does. Then it transcribes, labels speakers and summarizes **on the iPhone**:

- **Transcription:** Apple's on-device speech model (SpeechAnalyzer /
  SpeechTranscriber, the model behind Notes and Voice Memos).
- **Summaries, action items, speaker guesses, questions:** your choice of
  - **Apple Intelligence**, the on-device Foundation Model, with nothing to download, or
  - **a small Hugging Face model** running on the iPhone's GPU through MLX:
    Gemma 4 E4B, LFM2.5 2.6B, Gemma 4 E2B or Llama 3.2 3B. It's downloaded once,
    then works offline.

For each recording you get a summary, checkable action items, a mind map,
a transcript you can search, with speakers you can rename and lines you can
tap to jump to that moment, and a chat to ask questions about it.

Both models go through the same Foundation Models `LanguageModelSession` API.
Hugging Face models plug in through mlx-swift-lm's `MLXLanguageModel` adapter,
so you can switch in Settings without anything else changing.

Nothing is uploaded anywhere. The only network traffic is the one-time
downloads of the speech model (by iOS) and the Hugging Face model (if you pick one).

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
| Largest model (Gemma 4 E4B, needs Increased Memory Limit) | No | Yes |
| TestFlight / App Store | No | Yes ([guide](docs/SETUP.md#7-testflight-paid-account)) |

**WiFi transfer (paid account):** the project already asks for the Hotspot
Configuration capability. Turn on **Settings › Transfer › Use the Pocket's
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
| `AI/AIEngine.swift` | Apple model vs MLX/Hugging Face model, model download, sessions |
| `AI/Analysis.swift` | Summary prompts (from the desktop tool), long-recording chunking, `@Generable` speaker and insight extraction |
| `AI/Processor.swift` | The processing queue and the per-recording chat |

The Bluetooth logic is a direct port of pocket-libre's tested Python. Message
splitting, listing completeness and the duplicate-packet filter were checked
against its own test vectors.

**Long recordings.** Apple's on-device model has a context window of about 8K
tokens, roughly 20 minutes of conversation. Longer recordings are summarized
part by part, and the parts are then combined. The Hugging Face models take
much more per request, so long meetings come out more coherent with them.

## Limitations worth knowing

- **Speaker names are guesses.** iOS has no on-device voice diarization like
  pyannote, so the model works out who's talking from the words alone. The app
  marks them as guessed, and you can turn this off.
- **Processing happens while the app is open.** iOS gives a backgrounded app
  about 30 seconds, so a long transcription pauses if you leave the app and
  carries on when you come back.
- **Auto-download when a recording finishes** only works while the app is
  connected to the Pocket.
- **Apple's model may decline some content** because of its safety
  guardrails. The app says so; switch that recording to a Hugging Face model.
- WiFi transfer has only been confirmed on firmware 1.7 and 1.8 (by the
  desktop project).

## Troubleshooting

- **"No Pocket found":** wake it with the button, force-quit the vendor app,
  and keep it close. The Pocket stops advertising while anything is connected.
- **"The Pocket refused the session key":** the key is per vendor account,
  or, if you paired here, the one saved on this iPhone. A hardware reset clears it.
- **Hugging Face download stalls:** stay on WiFi and keep the app open. The
  Gemma 4 E4B download is several GB.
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
- Summaries, action items, speaker guesses, mind maps and Q&A from either
  Apple's on-device Foundation Model or a Hugging Face model running on the
  phone's GPU through MLX, both behind the same Foundation Models API
- Long-recording handling: summarizing part by part to fit small context windows
- Storage built for reinstalls: plain files in a folder you pick, with no
  database and nothing in the cloud
- An interactive mind map view, an action-item checklist, renamable color-coded
  speakers, transcript search with tap-to-seek, and a first-run setup flow
- Memory checks so large models fail politely instead of crashing the app
- A privacy manifest and TestFlight-ready project settings

## License

MIT, see [LICENSE](LICENSE). The portions adapted from pocket-libre are MIT
too, with its copyright notice kept in the LICENSE file.

Not affiliated with or endorsed by the maker of the Pocket recorder.
