import AVFoundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AudioPlayer {
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    /// Jump over the parts where nobody talks.
    var skipsSilence = UserDefaults.standard.bool(forKey: "skipsSilence") {
        didSet { UserDefaults.standard.set(skipsSilence, forKey: "skipsSilence") }
    }
    /// The transcript, which is where the talking is.
    @ObservationIgnored var segments: [TranscriptSegment] = []

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stopAt: Double?

    func load(_ url: URL) {
        guard player == nil else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.enableRate = true
        player?.prepareToPlay()
        duration = player?.duration ?? 0
    }

    func play() {
        guard let player else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func play(from start: Double, to end: Double? = nil) {
        seek(to: start)
        play()
        stopAt = end
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopAt = nil
        timer?.invalidate()
        tick()
    }

    func stop() {
        pause()
        player = nil
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        guard let player else { return }
        stopAt = nil
        player.currentTime = max(0, min(seconds, player.duration))
        currentTime = player.currentTime
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }

    var rate: Float {
        get { player?.rate ?? 1 }
        set { player?.rate = newValue }
    }

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if !player.isPlaying && isPlaying {
            isPlaying = false
            timer?.invalidate()
        }
        guard isPlaying else { return }
        if let stopAt, currentTime >= stopAt {
            pause()
        } else if skipsSilence, stopAt == nil, !segments.contains(where: { $0.start <= currentTime && currentTime < $0.end + 0.3 }),
                  let next = segments.first(where: { $0.start > currentTime }), next.start - currentTime > 1 {
            seek(to: next.start - 0.2)
        }
    }

    func activeSegmentStart(in segments: [TranscriptSegment]) -> Double? {
        segments.last { $0.start <= currentTime + 0.1 }?.start
    }

    func isActive(_ segment: TranscriptSegment) -> Bool {
        isPlaying || currentTime > 0 ? (segment.start <= currentTime && currentTime < segment.end) : false
    }
}

/// Plays short voice samples, one at a time.
@MainActor
@Observable
final class ClipPlayer {
    private(set) var playing: String?
    @ObservationIgnored private var player: AudioPlayer?
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func toggle(_ id: String, _ url: URL, from start: Double, to end: Double) {
        let same = playing == id
        stop()
        guard !same, FileManager.default.fileExists(atPath: url.path) else { return }
        let player = AudioPlayer()
        player.load(url)
        player.play(from: start, to: end)
        self.player = player
        playing = id
        watcher = Task { [weak self] in
            while !Task.isCancelled, player.isPlaying { try? await Task.sleep(for: .milliseconds(200)) }
            if !Task.isCancelled { self?.playing = nil }
        }
    }

    func stop() {
        watcher?.cancel()
        player?.stop()
        player = nil
        playing = nil
    }
}

/// Playback controls that float above the content.
struct PlayerBar: View {
    @Bindable var player: AudioPlayer
    @State private var scrubbing: Double?
    @State private var rate: Float = 1

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: Binding(get: { scrubbing ?? player.currentTime }, set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1)) { editing in
                if !editing, let value = scrubbing {
                    player.seek(to: value)
                    scrubbing = nil
                }
            }
            .controlSize(.mini)
            .accessibilityLabel("Position")
            HStack {
                Text(TranscriptText.time(scrubbing ?? player.currentTime))
                    .frame(width: 52, alignment: .leading)
                Spacer()
                HStack(spacing: 22) {
                    Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                        .accessibilityLabel("Back 15 seconds")
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 36)
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                        .accessibilityLabel("Forward 15 seconds")
                }
                .font(.title3)
                Spacer()
                Menu {
                    Picker("Speed", selection: $rate) {
                        ForEach([0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { Text(label($0)).tag($0) }
                    }
                    Toggle("Skip silence", systemImage: "forward.end", isOn: $player.skipsSilence)
                } label: {
                    Text(label(rate)).font(.footnote.bold())
                        .frame(width: 52, height: 36, alignment: .trailing)
                }
                .accessibilityLabel("Speed and silence")
            }
            .font(.caption.monospacedDigit())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal)
        .padding(.bottom, 6)
        .onChange(of: rate) { _, rate in player.rate = rate }
    }

    private func label(_ rate: Float) -> String { String(format: "%g×", rate) }
}
