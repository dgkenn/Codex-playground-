// Spoken cues on the watch. 9 December: the phone's announcements stopped YouTube and it did not
// come back. Here the audio session ducks other audio while a line is spoken (.duckOthers, voice-
// prompt mode) and is deactivated with .notifyOthersOnDeactivation afterwards, so the music returns
// to full volume. Haptics carry every cue anyway; the voice is optional (Settings on the watch).

import AVFoundation
import CoachCore

final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Voice()
    private let synth = AVSpeechSynthesizer()
    private let key = "pacecoach.voice.on"

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    override init() {
        super.init()
        synth.delegate = self
    }

    func say(_ text: String) {
        guard enabled else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            DiagnosticsLog.shared.record("voice", "audio session: \(error.localizedDescription)")
        }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: text)
        u.rate = 0.52
        synth.speak(u)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        release()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        release()
    }

    private func release() {
        guard !synth.isSpeaking else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            DiagnosticsLog.shared.record("voice", "release: \(error.localizedDescription)")
        }
    }
}
