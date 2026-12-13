import AVFoundation
import AppKit

final class AdhanAudioPlayer: NSObject, AVAudioPlayerDelegate, NSSoundDelegate {
    static let shared = AdhanAudioPlayer()

    private let volume: Float
    private var player: AVAudioPlayer?
    private var sound: NSSound?
    private var playedPrayers: Set<String> = []
    private(set) var currentPrayerName: String?
    private(set) var isPreviewPlayback = false
    private var playbackActivity: NSObjectProtocol?
    private var watchdog: Timer?

    private static let supportedAudioExtensions = ["caf", "mp3", "m4a", "aiff", "wav"]

    init(volume: Float = 1) {
        self.volume = volume
        super.init()
    }

    private func playSystemBeep() -> Bool {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/Submarine.aiff")
        if let beep = NSSound(contentsOf: url, byReference: true), start(beep) { return true }
        guard let fallback = NSSound(named: "Submarine")?.copy() as? NSSound else { return false }
        return start(fallback)
    }

    private func bundleURL(forResource name: String) -> URL? {
        for ext in Self.supportedAudioExtensions {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        return nil
    }

    func play(adhanType: AdhanType, customFilePath: String? = nil, prayerName: String? = nil) {
        guard adhanType != .none else { return }
        // Notification center callbacks need not arrive on the main run loop.
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.play(adhanType: adhanType, customFilePath: customFilePath, prayerName: prayerName)
            }
            return
        }
        if let prayerName, playedPrayers.contains(prayerName) { return }
        finishPlayback()
        guard startPlayback(adhanType, customFilePath: customFilePath, preview: false) else { return }
        if let prayerName {
            playedPrayers.insert(prayerName)
            currentPrayerName = prayerName
            NotificationCenter.default.post(name: .adhanDidStart, object: self, userInfo: ["prayerName": prayerName])
        }
    }

    func preview(adhanType: AdhanType, customFilePath: String? = nil) {
        stop()
        isPreviewPlayback = startPlayback(adhanType, customFilePath: customFilePath, preview: true)
        if !isPreviewPlayback {
            NotificationCenter.default.post(name: .adhanPreviewDidFinish, object: self)
        }
    }

    private func startPlayback(_ type: AdhanType, customFilePath: String?, preview: Bool) -> Bool {
        let url: URL?
        switch type {
        case .none: return false
        case .defaultBeep: url = nil
        case .custom:
            url = customFilePath.flatMap { URL(string: $0) }.flatMap {
                $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }
        default:
            url = type.bundleFileName.flatMap { bundleURL(forResource: $0) }
        }

        if let url {
            guard playURL(url) else { return false }
        } else {
            // A missing selection falls back to the beep only for a real prayer.
            guard type == .defaultBeep || !preview, playSystemBeep() else { return false }
        }
        playbackActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Playing adhan"
        )
        armWatchdog(after: url == nil ? 10 : duration + 15, position: 0)
        return true
    }

    private var duration: TimeInterval { sound?.duration ?? player?.duration ?? 0 }

    private func armWatchdog(after delay: TimeInterval, position: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            guard let self, self.watchdog === timer else { return }
            let now = self.sound?.currentTime ?? self.player?.currentTime ?? 0
            // Sleep or an output change can delay playback beyond the file duration.
            if (self.sound?.isPlaying ?? self.player?.isPlaying ?? false), now > position {
                self.armWatchdog(after: max(0, self.duration - now) + 15, position: now)
            } else {
                self.finishPlayback()
            }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        finishPlayback(notifyPreview: false)
    }

    private func finishPlayback(notifyPreview: Bool = true) {
        watchdog?.invalidate()
        watchdog = nil
        sound?.delegate = nil
        sound?.stop()
        sound = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        if let playbackActivity {
            ProcessInfo.processInfo.endActivity(playbackActivity)
            self.playbackActivity = nil
        }
        let prayer = currentPrayerName
        let wasPreview = isPreviewPlayback
        currentPrayerName = nil
        isPreviewPlayback = false
        if let prayer {
            NotificationCenter.default.post(name: .adhanDidStop, object: self, userInfo: ["prayerName": prayer])
        } else if wasPreview && notifyPreview {
            NotificationCenter.default.post(name: .adhanPreviewDidFinish, object: self)
        }
    }

    func markPrayerPlayed(_ prayerName: String) {
        playedPrayers.insert(prayerName)
    }

    func rearmPrayer(_ prayerName: String) {
        playedPrayers.remove(prayerName)
    }

    func resetPlayedPrayers() {
        playedPrayers.removeAll()
    }

    private func start(_ sound: NSSound) -> Bool {
        sound.volume = volume
        sound.delegate = self
        guard sound.play() else {
            sound.delegate = nil
            return false
        }
        self.sound = sound
        return true
    }

    private func playURL(_ url: URL) -> Bool {
        if let sound = NSSound(contentsOf: url, byReference: false), start(sound) { return true }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.volume = volume
            guard player.play() else { return false }
            self.player = player
            return true
        } catch {
            print("AdhanAudioPlayer: AVAudioPlayer failed: \(error)")
            return false
        }
    }

    // Both delegates can report a previous playback after a replacement starts.
    private func playbackEnded(_ source: AnyObject) {
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.sound || source === self.player else { return }
            self.finishPlayback()
        }
    }

    func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        playbackEnded(sound)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playbackEnded(player)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        playbackEnded(player)
    }
}
