// The run's sounds, on the watch and on the iPhone: a short chime, then the line spoken.
//
// Music ducks while a line is said and comes back after (.duckOthers, voice-prompt mode, then
// deactivated with .notifyOthersOnDeactivation; 9 December: the phone's announcements stopped YouTube
// and it did not come back). What makes it dependable:
//   - the watch app declares the Audio background mode: without it watchOS drops a workout app's
//     sound whenever the wrist is down (the cause of the silent run in December);
//   - the audio session is opened off the main thread and tried again once if it is refused;
//   - it is closed only when nothing is being said, so the end of one line cannot mute the next;
//   - the chime is a plain audio clip, so there is a sound even if the speech engine says nothing;
//   - speech that does not start within 3 s is logged and tried once more with a new synthesizer.
// Haptics carry every cue anyway.

import AVFoundation
import CoachCore

final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Voice()

    private final class Line {
        let text: String, chime: Chime?, started: ((Bool) -> Void)?
        var retried = false
        var spoke = false
        init(_ text: String, _ chime: Chime?, _ started: ((Bool) -> Void)?) { self.text = text; self.chime = chime; self.started = started }
    }

    private var synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var clips: [Chime: Data] = [:]
    private var current: Line?
    private var utterance: AVSpeechUtterance?
    private var waiting: [Line] = []
    private let audio = DispatchQueue(label: "zonetwo.voice")
    private let key = "pacecoach.voice.on"

    /// What happened to the last line, for the sound test and the log ("played on Speaker").
    @Published private(set) var status = ""

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    override init() {
        super.init()
        synth.delegate = self
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            DiagnosticsLog.shared.record("voice", began ? "interrupted by other audio" : "interruption over")
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            DiagnosticsLog.shared.record("voice", "audio services restarted")
            self?.freshSynth()
        }
    }

    /// Headphones, on this device: where the runner is listening.
    static var hasHeadphones: Bool {
        let ports: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { ports.contains($0.portType) }
    }

    static var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "no output"
    }

    var busy: Bool { current != nil }

    /// Say a line. `urgent` cuts in on what is being said; anything else waits its turn. `started` tells
    /// whether audio could be opened at all.
    func say(_ text: String, chime: Chime? = nil, urgent: Bool = true, force: Bool = false, started: ((Bool) -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.say(text, chime: chime, urgent: urgent, force: force, started: started) }
            return
        }
        guard enabled || force else { started?(false); return }
        let line = Line(text, chime, started)
        if urgent {
            waiting.removeAll()
            if current != nil {
                current = nil; utterance = nil
                player?.stop(); player = nil
                if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
            }
        }
        waiting.append(line)
        next()
    }

    private func next() {
        guard current == nil, !waiting.isEmpty else { return }
        let line = waiting.removeFirst()
        current = line
        audio.async { [weak self] in
            var problem = Self.open()
            if problem != nil { Thread.sleep(forTimeInterval: 0.3); problem = Self.open() }
            DispatchQueue.main.async { self?.begin(line, problem) }
        }
    }

    /// Opens the audio session; the error text when it is refused.
    private static func open() -> String? {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
            try s.setActive(true)
            return nil
        } catch {
            return "\(error.localizedDescription) (\((error as NSError).code))"
        }
    }

    private func begin(_ line: Line, _ problem: String?) {
        line.started?(problem == nil)
        guard line === current else { return }
        if let problem {
            status = "Sound refused: \(problem)"
            DiagnosticsLog.shared.record("voice", "audio session refused: \(problem)")
        } else {
            status = "Playing on \(Self.routeName)"
            DiagnosticsLog.shared.record("voice", "“\(line.text)” on \(Self.routeName), volume \(Int(AVAudioSession.sharedInstance().outputVolume * 100))%")
        }
        guard let c = line.chime else { speak(line); return }
        let data = clips[c] ?? c.wav()
        clips[c] = data
        do {
            let p = try AVAudioPlayer(data: data)
            p.delegate = self
            player = p
            if !p.play() { DiagnosticsLog.shared.record("voice", "chime did not start"); player = nil; speak(line) }
        } catch {
            DiagnosticsLog.shared.record("voice", "chime: \(error.localizedDescription)")
            speak(line)
        }
    }

    private func speak(_ line: Line) {
        guard line === current else { return }
        let u = AVSpeechUtterance(string: line.text)
        u.rate = 0.52
        u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode()) ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance = u
        synth.speak(u)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, line === self.current, !line.spoke else { return }
            DiagnosticsLog.shared.record("voice", "speech did not start\(line.retried ? " again" : ", trying once more")")
            self.status = "The chime played, but this device's voice did not start."
            self.freshSynth()
            if line.retried { self.finish(line) } else { line.retried = true; self.speak(line) }
        }
    }

    private func freshSynth() {
        synth.delegate = nil
        synth.stopSpeaking(at: .immediate)
        synth = AVSpeechSynthesizer()
        synth.delegate = self
    }

    private func finish(_ line: Line) {
        guard line === current else { return }
        current = nil; utterance = nil; player = nil
        if !waiting.isEmpty { next(); return }
        // The tail of the last word is still leaving the buffer: close a moment later, if still idle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.current == nil, self.waiting.isEmpty else { return }
            self.audio.async {
                do { try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation]) }
                catch { DiagnosticsLog.shared.record("voice", "release: \(error.localizedDescription)") }
            }
        }
    }

    // MARK: - delegates (any queue)

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) {
        DispatchQueue.main.async {
            guard p === self.player, let line = self.current else { return }
            self.player = nil
            self.speak(line)
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        DispatchQueue.main.async { if u === self.utterance { self.current?.spoke = true } }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { over(u) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { over(u) }

    private func over(_ u: AVSpeechUtterance) {
        DispatchQueue.main.async { if u === self.utterance, let line = self.current { self.finish(line) } }
    }
}
