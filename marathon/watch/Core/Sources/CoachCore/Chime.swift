// The sounds: a short tune before each spoken line, so a change is heard even when the words are lost
// in traffic or music, and even when the watch has no voice to speak with. Up means run, down means
// walk. Made here as WAV data, so there are no sound files to ship and the tunes are testable.

import Foundation

public enum Chime: String, CaseIterable, Sendable {
    case run, walk, done, turn, warn, info

    /// (frequency Hz, seconds)
    public var notes: [(hz: Double, s: Double)] {
        switch self {
        case .run: return [(659.3, 0.12), (880, 0.12), (1318.5, 0.24)]
        case .walk: return [(1046.5, 0.16), (659.3, 0.28)]
        case .done: return [(784, 0.13), (987.8, 0.13), (1174.7, 0.13), (1568, 0.34)]
        case .turn: return [(987.8, 0.14), (0, 0.06), (987.8, 0.14), (0, 0.06), (987.8, 0.22)]
        case .warn: return [(880, 0.12), (0, 0.05), (880, 0.18)]
        case .info: return [(1174.7, 0.16)]
        }
    }

    public var seconds: Double { notes.reduce(0) { $0 + $1.s } }

    /// 16-bit mono WAV. Each note has soft edges (no clicks) and a little second harmonic, which a
    /// watch's small speaker carries better than a pure tone.
    public func wav(rate: Int = 22_050, level: Double = 0.85) -> Data {
        var pcm: [Int16] = []
        for n in notes {
            let count = Int(n.s * Double(rate)), edge = min(count / 2, Int(0.012 * Double(rate)))
            for i in 0..<count {
                guard n.hz > 0 else { pcm.append(0); continue }
                let t = Double(i) / Double(rate)
                let env = min(1, Double(min(i, count - 1 - i)) / Double(max(1, edge)))
                let v = (sin(2 * .pi * n.hz * t) + 0.35 * sin(4 * .pi * n.hz * t)) / 1.35
                pcm.append(Int16(max(-1, min(1, v * env * level)) * 32_767))
            }
        }
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = pcm.count * 2
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in pcm { u16(Int(UInt16(bitPattern: s))) }
        return d
    }
}

extension Cue {
    public var chime: Chime {
        switch self {
        case .run: return .run
        case .walk: return .walk
        case .cooldown: return .done
        case .turnAround: return .turn
        case .easeOff, .easeOffPower, .fuel, .hrLost, .noSensor: return .warn
        case .hrBack, .uphill, .downhill, .talkCheck: return .info
        }
    }

    /// Changes what the runner does now: cuts in on anything being said. The rest waits its turn.
    public var urgent: Bool {
        switch self {
        case .run, .walk, .cooldown, .turnAround: return true
        default: return false
        }
    }
}
