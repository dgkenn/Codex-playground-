// The run as a picture to share: a night map with the route lit by the heart, the three headline
// numbers and the heart's story, story-sized (1080 × 1920). Also the bits the summary and the card
// share: route colours, the map's framing and the place name.

import CoreLocation
import MapKit
import SwiftUI
import UIKit
import CoachCore

enum RunLook {
    static let over = Theme.bad

    static func color(_ z: RouteZone) -> Color {
        switch z {
        case .recovering: return Theme.sky
        case .inBand: return Theme.coral
        case .over: return over
        case .unknown: return Theme.sand.opacity(0.8)
        case .running: return Theme.coral
        case .walking: return Theme.sky
        }
    }

    static func coords(_ s: CompactSession) -> [CLLocationCoordinate2D] {
        s.route.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
    }

    /// The route's bounding box with room around it; `top` and `bottom` are shares of its height,
    /// so the line sits clear of the status bar and of the fade at the bottom.
    static func rect(_ c: [CLLocationCoordinate2D], top: Double, bottom: Double, sides: Double) -> MKMapRect {
        let pts = c.map(MKMapPoint.init)
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0, minY = ys.min() ?? 0, maxY = ys.max() ?? 0
        let w = max(maxX - minX, 600), h = max(maxY - minY, 600)   // ~a few hundred metres at least
        return MKMapRect(x: minX - w * sides, y: minY - h * top, width: w * (1 + 2 * sides), height: h * (1 + top + bottom))
    }

    /// "South Boston, Boston" for where the run started.
    static func place(_ c: CLLocationCoordinate2D?) async -> String? {
        guard let c else { return nil }
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first else { return nil }
        var parts: [String] = []
        for n in [p.subLocality, p.locality, p.subLocality == nil && p.locality == nil ? p.administrativeArea : nil].compactMap({ $0 }) where !parts.contains(n) {
            parts.append(n)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func eyebrow(_ s: CompactSession) -> String {
        guard let d = DateText.date(s.startedAt) else { return "" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased() + " · " + d.formatted(date: .omitted, time: .shortened)
    }

    static func title(_ s: CompactSession) -> String {
        DateText.date(s.startedAt).map { RouteHeart.title($0) } ?? "Run"
    }

    /// "Run-walk · 5 × 3 min" from the session title.
    static func kind(_ s: CompactSession) -> String {
        s.title.replacingOccurrences(of: "Run-walk: ", with: "Run-walk · ")
    }
}

@MainActor
enum RunShare {
    static let size = CGSize(width: 360, height: 640)

    static func image(_ s: CompactSession, summary: RunSummary?, place: String?, miles: Bool) async -> UIImage? {
        let map = await mapImage(s, size: CGSize(width: size.width, height: 430))
        let r = ImageRenderer(content: ShareCardView(session: s, summary: summary, place: place, miles: miles, map: map)
            .frame(width: size.width, height: size.height))
        r.scale = 3
        let img = r.uiImage
        DiagnosticsLog.shared.record("share", img == nil ? "card failed" : "card ready (map \(map == nil ? "none" : "ok"))")
        return img
    }

    /// A dark, quiet map with the route drawn on it in the heart's colours, glowing.
    static func mapImage(_ s: CompactSession, size: CGSize) async -> UIImage? {
        let c = RunLook.coords(s)
        guard c.count >= 2 else { return nil }
        let o = MKMapSnapshotter.Options()
        o.mapRect = RunLook.rect(c, top: 0.3, bottom: 0.75, sides: 0.22)
        o.size = size
        o.traitCollection = UITraitCollection { t in t.userInterfaceStyle = .dark; t.displayScale = 3 }
        let conf = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        conf.pointOfInterestFilter = .excludingAll
        o.preferredConfiguration = conf
        guard let snap = try? await MKMapSnapshotter(options: o).start() else { return nil }
        let stretches = RouteHeart.stretches(s)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 3
        let lines = stretches.map { RouteSnap.shared.coords(s, from: $0.from, to: $0.to) }
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            snap.image.draw(in: CGRect(origin: .zero, size: size))
            let g = ctx.cgContext
            g.setLineCap(.round); g.setLineJoin(.round)
            for pass in 0..<3 {
                for (st, line) in zip(stretches, lines) where st.to > st.from && line.count >= 2 {
                    let path = UIBezierPath()
                    path.move(to: snap.point(for: line[0]))
                    for p in line.dropFirst() { path.addLine(to: snap.point(for: p)) }
                    let col = UIColor(RunLook.color(st.zone))
                    g.addPath(path.cgPath)
                    switch pass {
                    case 0: g.setStrokeColor(col.withAlphaComponent(0.18).cgColor); g.setLineWidth(18)
                    case 1: g.setStrokeColor(col.withAlphaComponent(0.35).cgColor); g.setLineWidth(9)
                    default: g.setStrokeColor(col.cgColor); g.setLineWidth(3.5)
                    }
                    g.strokePath()
                }
            }
            let a = snap.point(for: c[0]), b = snap.point(for: c[c.count - 1])
            UIColor(Theme.sand).setFill()
            UIBezierPath(ovalIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)).fill()
            UIColor(Theme.coral).setFill()
            UIBezierPath(ovalIn: CGRect(x: b.x - 6, y: b.y - 6, width: 12, height: 12)).fill()
            UIColor.white.setStroke()
            let ring = UIBezierPath(ovalIn: CGRect(x: b.x - 6, y: b.y - 6, width: 12, height: 12)); ring.lineWidth = 2; ring.stroke()
        }
    }
}

/// The picture itself (360 × 640 points, rendered at 3×).
struct ShareCardView: View {
    let session: CompactSession
    let summary: RunSummary?
    let place: String?
    let miles: Bool
    let map: UIImage?

    var body: some View {
        ZStack(alignment: .top) {
            Theme.inkDeep
            if let map {
                Image(uiImage: map).resizable().frame(width: 360, height: 430)
                    .overlay(LinearGradient(stops: [.init(color: Theme.inkDeep.opacity(0.7), location: 0),
                                                     .init(color: .clear, location: 0.18),
                                                     .init(color: .clear, location: 0.55),
                                                     .init(color: Theme.inkDeep, location: 1)],
                                            startPoint: .top, endPoint: .bottom))
            } else {
                Image(systemName: "heart.fill").font(.system(size: 220)).foregroundStyle(Theme.sunrise).opacity(0.18).padding(.top, 90)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "heart.fill").foregroundStyle(Theme.sunrise)
                    Text("ZONE TWO").font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(3).foregroundStyle(Theme.sand)
                }
                Spacer()
                Text(([RunLook.eyebrow(session)] + [place?.uppercased()].compactMap { $0 }).joined(separator: " · "))
                    .font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(Theme.coral).lineLimit(1)
                Text(RunLook.title(session)).font(Theme.display(30, .heavy)).foregroundStyle(Theme.sand)
                    .lineLimit(1).minimumScaleFactor(0.7).padding(.top, 4)
                HStack(alignment: .top, spacing: 0) {
                    ForEach(summary?.headline.prefix(3).map { $0 } ?? []) { m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.text(m.value, miles: miles)).font(Theme.display(26, .heavy)).foregroundStyle(Theme.sand)
                                .lineLimit(1).minimumScaleFactor(0.6)
                            Text(SummaryUnits.label(m, miles: miles).uppercased()).font(.system(size: 8.5, weight: .bold)).tracking(0.8)
                                .foregroundStyle(Theme.sand.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 14)
                Capsule().fill(Theme.sunrise).frame(height: 2).padding(.vertical, 16)
                heartRow
                legend.padding(.top, 14)
                Text("Run by heart.").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(Theme.sand.opacity(0.45))
                    .padding(.top, 14)
            }
            .padding(.horizontal, 26).padding(.top, 26).padding(.bottom, 24)
        }
        .frame(width: 360, height: 640)
        .environment(\.colorScheme, .dark)
    }

    private var heartRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(Theme.coral)
            Text(session.stats.avgHr.map { "\($0)" } ?? "—").font(Theme.display(34, .heavy)).foregroundStyle(Theme.coral)
            Text("AVG BPM").font(.system(size: 8.5, weight: .bold)).tracking(0.8).foregroundStyle(Theme.sand.opacity(0.55))
            Spacer()
            if let sh = RouteHeart.shares(session) {
                Text("\(sh.inBand)%").font(Theme.display(34, .heavy)).foregroundStyle(Theme.sand)
                Text("IN BAND").font(.system(size: 8.5, weight: .bold)).tracking(0.8).foregroundStyle(Theme.sand.opacity(0.55))
            }
        }
    }

    private var legend: some View {
        let present = Set(RouteHeart.stretches(session).map(\.zone))
        return HStack(spacing: 12) {
            ForEach([RouteZone.recovering, .inBand, .over, .running, .walking].filter { present.contains($0) }, id: \.self) { z in
                HStack(spacing: 4) {
                    Circle().fill(RunLook.color(z)).frame(width: 6, height: 6)
                    Text(z.label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.sand.opacity(0.7))
                }
            }
        }
    }
}

enum SummaryUnits {
    static func label(_ m: SummaryMetric, miles: Bool) -> String {
        switch m.key {
        case "distance": return miles ? "miles" : "km"
        case "pace": return miles ? "min / mi" : "min / km"
        default: return m.title
        }
    }
}

/// The card, big, with the share button under it.
struct ShareRunSheet: View {
    let image: UIImage?
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(Theme.muted.opacity(0.4)).frame(width: 40, height: 5).padding(.top, 10)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
                    .padding(.horizontal, 36)
                ShareLink(item: Image(uiImage: image), preview: SharePreview(title, image: Image(uiImage: image))) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Capsule().fill(Theme.sunrise)).foregroundStyle(Theme.inkDeep)
                }
                .padding(.horizontal, 24)
            } else {
                Spacer()
                ProgressView("Drawing your run…")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.ground.ignoresSafeArea())
    }
}
