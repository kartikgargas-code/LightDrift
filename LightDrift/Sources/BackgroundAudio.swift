import AVFoundation
import Foundation

/// Holds one silent loop so a WiZ bulb can be driven while the app is in the background.
/// The audio session is configured exactly once — playback, mixed with other apps, nothing else —
/// and is never re-configured while the app runs, so another app that keeps its own silent loop
/// (an alarm app, for example) is never interrupted. Nothing here ever claims the lock-screen
/// player: no now-playing info and no remote command handlers exist anywhere in this app.
final class BackgroundAudio {
    static let shared = BackgroundAudio()

    private var player: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?
    private var configured = false
    private(set) var isRunning = false
    var onInterruption: ((Bool) -> Void)?

    private init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber,
                  let type = AVAudioSession.InterruptionType(rawValue: value.uintValue) else { return }
            self?.onInterruption?(type == .began)
        }
    }

    /// Starts (or keeps) the silent loop. The category is set once and then left alone.
    @discardableResult func start() -> Bool {
        if isRunning, player?.isPlaying == true {
            return true
        }
        do {
            let session = AVAudioSession.sharedInstance()
            if !configured {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                configured = true
            }
            try session.setActive(true)

            if player == nil {
                let url = try silentFileURL()
                let created = try AVAudioPlayer(contentsOf: url)
                created.numberOfLoops = -1
                created.volume = 0
                created.prepareToPlay()
                player = created
            }
            player?.play()
            isRunning = player?.isPlaying == true
            return isRunning
        } catch {
            Log.line("error starting background audio: \(error.localizedDescription)")
            isRunning = false
            return false
        }
    }

    /// Pauses the loop and steps out of the audio session without telling other apps to change anything.
    func stop() {
        guard isRunning else { return }
        player?.pause()
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    private func silentFileURL() throws -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = folder.appendingPathComponent("lightdrift-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        var data = Data()
        let sampleRate: UInt32 = 44100
        let dataSize: UInt32 = sampleRate * 2

        func appendU32(_ value: UInt32) {
            data.append(contentsOf: [
                UInt8(value & 0xff),
                UInt8((value >> 8) & 0xff),
                UInt8((value >> 16) & 0xff),
                UInt8((value >> 24) & 0xff)
            ])
        }

        func appendU16(_ value: UInt16) {
            data.append(contentsOf: [
                UInt8(value & 0xff),
                UInt8((value >> 8) & 0xff)
            ])
        }

        data.append(contentsOf: Array("RIFF".utf8))
        appendU32(36 + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(sampleRate)
        appendU32(sampleRate * 2)
        appendU16(2)
        appendU16(16)
        data.append(contentsOf: Array("data".utf8))
        appendU32(dataSize)
        data.append(Data(count: Int(dataSize)))

        try data.write(to: url, options: .atomic)
        return url
    }
}
