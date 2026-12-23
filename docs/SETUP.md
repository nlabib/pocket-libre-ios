# Setting up Pocket Pal

This guide takes you from a fresh clone to Pocket Pal running on your iPhone,
then optionally to TestFlight. It takes about 20 minutes the first time,
mostly waiting for Xcode to download and build packages.

## 1. What you need

| | |
|---|---|
| Mac | Apple silicon, with **Xcode 27** or newer (free from the Mac App Store) |
| iPhone | **iOS 27** or newer. Apple Intelligence on (iPhone 15 Pro or newer) if you want Apple's model |
| Git LFS | One of the packages (LiteRT-LM) won't download without it: `brew install git-lfs`, then `git lfs install` |
| Recorder | A Pocket recorder (`PKT01`) |
| Apple account | Free works for your own phone. Paid ($99/yr) for TestFlight, WiFi transfer and the largest model |

MLX (which runs most of the downloaded models) needs a real GPU, so the app can't
run in the iOS Simulator. Use a real iPhone.

## 2. Get the code

```bash
git clone <this repository's URL> pocket-pal
cd pocket-pal
open PocketLibre.xcodeproj
```

Xcode starts fetching the Swift packages: mlx-swift-lm, swift-huggingface
and swift-transformers, plus whisper.cpp and their dependencies. Wait until the **Package
Dependencies** list in the left sidebar shows version numbers.

## 3. Allow the MLX macro

The first build stops with *Macro "MLXHuggingFaceMacros" must be enabled*.
Click the warning, then **Trust & Enable**. The macro comes from Apple's
open-source [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) and
only generates the code that downloads models.

## 4. Signing

Select the **PocketLibre** project › **PocketLibre** target › **Signing &
Capabilities**.

1. **Team:** click **Add Account…** if needed, then pick your team.
2. **Bundle Identifier:** it defaults to `com.<your Mac username>.pocketlibre`.
   If Xcode says it's unavailable, change it to anything unique, such as
   `com.yourname.pocketpal`.

The project asks for two capabilities that **only paid accounts** can sign:
*Increased Memory Limit* (lets the larger AI models load) and *Hotspot
Configuration* (lets the app join the recorder's WiFi for fast downloads).

- **Paid account:** nothing to do. Xcode registers both automatically.
- **Free account:** delete both capabilities in **Signing & Capabilities**
  (the trash icon on each). Everything else works; stick to the smaller
  models (LFM3 1.7B or Llama 3.2 1B) and Bluetooth transfer.

## 5. Run it on your iPhone

1. Connect the iPhone by cable (or the same WiFi network, after the first time).
2. On the iPhone: **Settings › Privacy & Security › Developer Mode** on, then restart.
3. In Xcode, pick your iPhone at the top of the window and press **Run (▶)**.
4. **Free account only:** the first launch is blocked until you trust
   yourself: **Settings › General › VPN & Device Management** › your Apple
   ID › **Trust**. Then press Run again.

With a free account the app stops opening after 7 days; press Run again to
reinstall. Your recordings and settings stay.

## 6. First launch

The app walks you through four screens:

1. **Privacy.** Everything is processed on the phone.
2. **Folder.** In the picker, open **On My iPhone**, create a folder such as
   `Pocket Recordings`, and choose it. Files there stay on the phone and
   survive reinstalling the app. Choosing the same folder after a reinstall
   brings your whole library back.
3. **Recorder.** Either paste its 16-character session key, or pair a
   freshly reset recorder (see below).
4. **AI model.** Apple Intelligence (nothing to download), or a downloaded
   model (downloaded once over WiFi, then offline).

### Session key or pairing?

- **Pair** if you don't need the vendor app any more. Hardware-reset the
  recorder (triple-click the side button so the LED blinks red, then hold
  until the blinking stops), close the vendor app, and tap **Pair a reset
  Pocket**. The recorder then only accepts this app's key until its next reset.
- **Use the vendor app's key** to keep using both. On Android:
  `adb logcat | grep -i distinct_id`, then take the first 16 characters. Other
  methods are in
  [pocket-libre's README](https://github.com/shahcolate/pocket-libre#getting-your-session-key).

## 7. TestFlight (paid account)

1. In [App Store Connect](https://appstoreconnect.apple.com), go to **Apps › + › New
   App**: platform iOS, your bundle identifier from step 4, and a name that's
   unique on the App Store, for example "Pocket Pal: Recorder Notes".
2. In Xcode, set the run destination to **Any iOS Device (arm64)**, then
   **Product › Archive**.
3. When the Organizer opens: **Distribute App › App Store Connect ›
   Distribute**.
4. After about 10–30 minutes the build appears under **TestFlight** in App
   Store Connect. Add yourself (and up to 100 people on your team) as
   **internal testers**. Testers outside your team need a short beta review first.
5. Install **TestFlight** from the App Store on the iPhone and accept the invite.

Each TestFlight build works for 90 days. Raise **Build** (CURRENT_PROJECT_VERSION)
by one before each new upload.

The app already declares what App Store Connect asks about: a privacy manifest
(no data collected, no tracking) and `ITSAppUsesNonExemptEncryption = NO`.

## Troubleshooting

| Problem | Fix |
|---|---|
| "Signing requires a development team" | Pick a team in step 4 |
| "…Increased Memory Limit / Hotspot Configuration… not supported" | Free account: remove both capabilities (step 4) |
| "Developer App Certificate is not trusted" | Step 5.4 |
| "Unlock iPhone to Continue" | Unlock the phone; Xcode carries on |
| App closes while loading a downloaded model | The model is too big for the memory iOS allows. Pick Llama 3.2 1B, close other apps, or use a paid account so the Increased Memory Limit capability applies |
| "No Pocket found" | Wake the recorder, close the vendor app (it takes one connection at a time), and keep it near the phone |
| A build error after updating Xcode | **File › Packages › Reset Package Caches**, then build again |
