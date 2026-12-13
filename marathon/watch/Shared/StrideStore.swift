// The athlete's stride (metres per step, running and walking), learned on good GPS and kept between runs.

import Foundation
import CoachCore

enum StrideStore {
    static let key = "zonetwo.stride"

    static func load() -> StrideModel {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(StrideModel.self, from: $0) } ?? StrideModel()
    }

    static func save(_ m: StrideModel) {
        guard !AppInfo.isDemo, let d = try? JSONEncoder().encode(m) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }
}
