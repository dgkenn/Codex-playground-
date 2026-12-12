// Shoes: mileage per pair, a reminder before they're worn out (most road shoes last 500-800 km),
// a default pair per kind of run, and more than one pair per run when that's what happened.

import Foundation

public struct Shoe: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Kilometres already on them when added.
    public var startKm: Double
    public var retireKm: Double
    /// Plan session types this pair is the default for ("easy", "long", "intervals"...); empty: none.
    public var defaultFor: [String]
    public var retired: Bool

    public init(id: String = UUID().uuidString, name: String, startKm: Double = 0, retireKm: Double = 700,
                defaultFor: [String] = [], retired: Bool = false) {
        self.id = id; self.name = name; self.startKm = startKm; self.retireKm = retireKm
        self.defaultFor = defaultFor; self.retired = retired
    }
}

public struct ShoeBook: Codable, Equatable, Sendable {
    public var shoes: [Shoe] = []
    /// Run (startedAt) → the pairs worn.
    public var worn: [String: [String]] = [:]

    public init() {}

    public var active: [Shoe] { shoes.filter { !$0.retired } }

    public func km(_ shoe: Shoe, runs: [CompactSession]) -> Double {
        let mine = runs.filter { worn[$0.startedAt]?.contains(shoe.id) == true }
        return shoe.startKm + mine.reduce(0) { $0 + Double($1.stats.distanceM) / 1000 }
    }

    /// The pair(s) a new run wears unless the runner says otherwise: the default for its kind, else
    /// the only active pair, else the one used most recently.
    public func defaults(for type: String?, runs: [CompactSession]) -> [String] {
        let live = active
        if let t = type, let s = live.first(where: { $0.defaultFor.contains(t) }) { return [s.id] }
        if let s = live.first(where: { $0.defaultFor.contains("any") }) { return [s.id] }
        if live.count == 1 { return [live[0].id] }
        let recent = runs.sorted { $0.startedAt > $1.startedAt }.compactMap { worn[$0.startedAt]?.first }
        if let id = recent.first(where: { id in live.contains { $0.id == id } }) { return [id] }
        return []
    }

    /// Give every run without shoes its default pair. Returns how many were assigned.
    @discardableResult
    public mutating func assignDefaults(_ runs: [CompactSession], type: (CompactSession) -> String?) -> Int {
        var n = 0
        for r in runs.sorted(by: { $0.startedAt < $1.startedAt }) where worn[r.startedAt] == nil {
            let ids = defaults(for: type(r), runs: runs)
            if !ids.isEmpty { worn[r.startedAt] = ids; n += 1 }
        }
        return n
    }

    /// Pairs at 90% of their life or more.
    public func wearing(runs: [CompactSession]) -> [(shoe: Shoe, km: Double)] {
        active.map { ($0, km($0, runs: runs)) }.filter { $0.1 >= $0.0.retireKm * 0.9 }
    }
}
