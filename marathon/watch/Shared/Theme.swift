// Zone Two's look: "Dawn", run by heart. A deep ink-blue night, a coral-to-gold sunrise heart for
// the one thing that matters on a screen, soft sand for text on dark. Numbers in SF Rounded. Semantic
// colours (green, amber, red) stay separate from the brand accent.

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum Theme {
    static let coral = Color(red: 1.0, green: 0.416, blue: 0.302)        // #FF6A4D
    static let gold = Color(red: 1.0, green: 0.71, blue: 0.29)           // #FFB54A
    static let sand = Color(red: 0.953, green: 0.894, blue: 0.827)       // #F3E4D3
    static let inkDeep = Color(red: 0.055, green: 0.086, blue: 0.188)    // #0E1630
    static let inkHigh = Color(red: 0.157, green: 0.212, blue: 0.416)    // #28366A
    static let sky = Color(red: 0.49, green: 0.66, blue: 1.0)            // Zone 2 blue

    static let sunrise = LinearGradient(colors: [gold, coral], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let night = LinearGradient(colors: [inkDeep, inkHigh], startPoint: .top, endPoint: .bottom)

    #if canImport(UIKit) && !os(watchOS)
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    /// The page behind cards: a pale cool mist by day, the night sky by night.
    static let ground = dynamic(0xF2F1EF, 0x0B1122)
    static let card = dynamic(0xFFFFFF, 0x161F38)
    static let ink = dynamic(0x14203F, 0xF3EEE7)
    static let muted = dynamic(0x5C6684, 0x9AA3BD)

    /// Navigation titles in SF Rounded, the brand's voice.
    private static let inkUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xF3EEE7) : UIColor(hex: 0x14203F) }

    static func applyAppearance() {
        let a = UINavigationBarAppearance()
        a.configureWithTransparentBackground()
        func rounded(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.preferredFont(forTextStyle: style)
            let f = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
            return UIFont(descriptor: f.fontDescriptor.withDesign(.rounded) ?? f.fontDescriptor, size: base.pointSize)
        }
        a.largeTitleTextAttributes = [.font: rounded(.largeTitle, .heavy), .foregroundColor: inkUI]
        a.titleTextAttributes = [.font: rounded(.headline, .bold), .foregroundColor: inkUI]
        UINavigationBar.appearance().standardAppearance = a
        UINavigationBar.appearance().scrollEdgeAppearance = a
        UINavigationBar.appearance().compactAppearance = a
    }
    #endif

    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .rounded) }
}

#if canImport(UIKit) && !os(watchOS)
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// A list on the brand's ground instead of system grey.
    func dawnList() -> some View {
        scrollContentBackground(.hidden).background(Theme.ground.ignoresSafeArea())
    }
}
#endif

/// The brand mark in motion: a sunrise heart that beats at a resting rhythm (still when the runner
/// asks for less motion).
struct BeatingHeart: View {
    var size: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beat = false

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: size))
            .foregroundStyle(Theme.sunrise)
            .scaleEffect(beat ? 1.08 : 1)
            .shadow(color: Theme.coral.opacity(beat ? 0.55 : 0.25), radius: beat ? 18 : 8)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) { beat = true }
            }
            .accessibilityLabel("Zone Two")
    }
}
