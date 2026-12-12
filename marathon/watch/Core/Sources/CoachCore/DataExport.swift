// Everything Claude needs to audit and debug, as files for the athlete's private data repository
// (default dgkenn/zone-two-data), so questions can be answered from a Claude Code session without
// pasting anything:
//
//   index.json                      one line per run: when, what, distance, heart-rate coverage, sources
//   runs/YYYY/<started-at>.json     every run, the full compact session (immutable once written)
//   state/coach.json                the coach's book: step, limits estimate, profile, talk tests,
//                                   verdicts, niggles, readiness nights, plan position
//   state/plan.json                 the training plan in force
//   state/app.json                  app and build, device, sync time, settings that shape behaviour
//   diagnostics/phone.log           the iPhone's diagnostics log (sync, health, limits, crashes, hangs)
//   diagnostics/watch.log           the watch's (sensors, Bluetooth, workout, cues), sent after each run
//
// Paths and contents are decided here (testable); the iPhone only uploads them.

import Foundation

public struct ExportFile: Equatable, Sendable {
    public let path: String
    public let data: Data
}

public enum DataExport {
    public static func runPath(_ s: CompactSession) -> String {
        let year = String(s.startedAt.prefix(4))
        return "runs/\(year)/\(SessionStore.fileName(for: s.startedAt))"
    }

    public static func files(runs: [CompactSession], book: CoachBookState, plan: TrainingPlan?, phoneLog: String,
                             watchLog: String?, app: [String: String], now: Date = Date()) -> [ExportFile] {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        var out: [ExportFile] = []
        for s in runs.sorted(by: { $0.startedAt < $1.startedAt }) {
            out.append(ExportFile(path: runPath(s), data: Data(s.json(pretty: true).utf8)))
        }
        let index: [[String: String]] = runs.sorted { $0.startedAt > $1.startedAt }.map { s in
            var row: [String: String] = [
                "started_at": s.startedAt, "title": s.title, "file": runPath(s),
                "source": s.stats.source, "duration_s": "\(s.stats.durationS)", "distance_m": "\(s.stats.distanceM)",
                "hr_coverage_pct": "\(s.stats.hrCoveragePct)",
            ]
            if let b = s.stats.hrBandPct { row["hr_band_pct"] = "\(b)" }
            if let hb = s.stats.hrBlocks { row["blocks"] = "\(hb.blocksFull)/\(hb.runBlocks) full, \(hb.blocksCut) cut, ended by \(hb.endedBy ?? "-")" }
            if let a = s.stats.avgHr { row["avg_hr"] = "\(a)" }
            return row
        }
        if let d = try? enc.encode(index) { out.append(ExportFile(path: "index.json", data: d)) }
        if let d = try? enc.encode(book) { out.append(ExportFile(path: "state/coach.json", data: d)) }
        if let p = plan, let d = try? enc.encode(p) { out.append(ExportFile(path: "state/plan.json", data: d)) }
        var appInfo = app
        appInfo["synced_at"] = ISO8601DateFormatter().string(from: now)
        if let d = try? enc.encode(appInfo) { out.append(ExportFile(path: "state/app.json", data: d)) }
        out.append(ExportFile(path: "diagnostics/phone.log", data: Data(phoneLog.utf8)))
        if let w = watchLog { out.append(ExportFile(path: "diagnostics/watch.log", data: Data(w.utf8))) }
        return out
    }

    /// Git's blob id for some contents (so unchanged files are not uploaded again).
    public static func gitBlobSha(_ data: Data) -> String {
        var bytes = [UInt8]("blob \(data.count)\0".utf8)
        bytes.append(contentsOf: data)
        return SHA1.hex(bytes)
    }
}

/// A small SHA-1 (only for git blob ids; nothing secret depends on it).
enum SHA1 {
    static func hex(_ message: [UInt8]) -> String {
        var h0: UInt32 = 0x67452301, h1: UInt32 = 0xEFCDAB89, h2: UInt32 = 0x98BADCFE, h3: UInt32 = 0x10325476, h4: UInt32 = 0xC3D2E1F0
        var m = message
        let ml = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8((ml >> (UInt64(i) * 8)) & 0xff)) }
        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        for chunk in stride(from: 0, to: m.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = UInt32(m[b]) << 24 | UInt32(m[b + 1]) << 16 | UInt32(m[b + 2]) << 8 | UInt32(m[b + 3])
            }
            for i in 16..<80 { w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32) = i < 20 ? ((b & c) | (~b & d), 0x5A827999)
                    : i < 40 ? (b ^ c ^ d, 0x6ED9EBA1)
                    : i < 60 ? ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                    : (b ^ c ^ d, 0xCA62C1D6)
                let t = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = rotl(b, 30); b = a; a = t
            }
            h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d; h4 &+= e
        }
        return [h0, h1, h2, h3, h4].map { String(format: "%08x", $0) }.joined()
    }
}
