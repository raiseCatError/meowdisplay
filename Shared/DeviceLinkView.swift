import SwiftUI

/// The state the link between two devices shows. It is drawn from live state, so it can't say
/// "ready" while nothing is reachable.
enum DeviceLinkState: Equatable, Sendable {
    /// This device is looking; the other one hasn't been seen.
    case looking
    /// The other device is nearby but not paired.
    case found
    /// The two trust each other; no session.
    case paired
    /// A session is being set up.
    case connecting
    /// The Mac's screen is on the other device.
    case streaming
    /// Something needs attention (an answer that never came, a permission, an identity change).
    case attention
}

enum DeviceLinkKind: Equatable, Sendable {
    case mac, iPad, iPhone

    var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .iPad: "ipad.landscape"
        case .iPhone: "iphone"
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .mac: "Mac"
        case .iPad: "iPad"
        case .iPhone: "iPhone"
        }
    }
}

/// Two devices and the link between them: MeowDisplay's one status motif, from the setup hero to a
/// row on Home to the Mac's menu bar header. Motion only explains a change (looking, connecting);
/// nothing loops while streaming, and under Reduce Motion every state is a still picture.
struct DeviceLinkView: View {
    let mac: String?
    let other: String?
    let otherKind: DeviceLinkKind
    let state: DeviceLinkState
    /// Height of the device glyphs; the whole view is about 3.4 times as wide.
    var glyphSize: CGFloat = 44
    /// Fixes animated states at one moment (0...1) for still renders; nil animates.
    var frozenPhase: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: glyphSize * 0.22) {
            device(.mac, present: true)
            link
                .frame(width: glyphSize * 1.7, height: glyphSize * 0.5)
            device(otherKind, present: state != .looking)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private func device(_ kind: DeviceLinkKind, present: Bool) -> some View {
        Image(systemName: kind.symbol)
            .font(.system(size: glyphSize * 0.82, weight: .light))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(present ? Color.primary : Color.secondary.opacity(0.45))
            .frame(width: glyphSize * 1.25, height: glyphSize)
    }

    @ViewBuilder
    private var link: some View {
        let phase = frozenPhase ?? (reduceMotion ? 0.5 : nil)
        if let phase {
            LinkCanvas(state: state, phase: phase, scale: glyphSize / 44)
        } else if state == .looking || state == .connecting {
            TimelineView(.animation) { context in
                let period = state == .looking ? 2.4 : 1.2
                let t = context.date.timeIntervalSinceReferenceDate
                LinkCanvas(state: state, phase: t.truncatingRemainder(dividingBy: period) / period,
                           scale: glyphSize / 44)
            }
        } else {
            LinkCanvas(state: state, phase: 0.5, scale: glyphSize / 44)
        }
    }

    private var accessibilityText: Text {
        let macName = mac.map { Text(verbatim: $0) } ?? Text("Your Mac")
        let otherName = other.map { Text(verbatim: $0) } ?? Text(otherKind.name)
        let status: Text = switch state {
        case .looking: Text("Looking")
        case .found: Text("Nearby, not paired")
        case .paired: Text("Paired")
        case .connecting: Text("Connecting")
        case .streaming: Text("Showing your screen")
        case .attention: Text("Needs attention")
        }
        return Text("\(macName) and \(otherName): \(status)")
    }
}

private struct LinkCanvas: View {
    let state: DeviceLinkState
    let phase: Double
    let scale: CGFloat

    var body: some View {
        Canvas { context, size in
            let y = size.height / 2
            let inset: CGFloat = 2 * scale
            let start = CGPoint(x: inset, y: y)
            let end = CGPoint(x: size.width - inset, y: y)
            let width = 2 * scale

            switch state {
            case .looking, .found:
                // Dots; while looking they drift toward the unseen device.
                let spacing = 9 * scale
                let drift = state == .looking ? CGFloat(phase) * spacing : 0
                var x = start.x + drift
                while x <= end.x {
                    let fade = state == .looking ? max(0.15, 1 - (x - start.x) / (end.x - start.x)) : 0.9
                    let dot = CGRect(x: x - width, y: y - width, width: width * 2, height: width * 2)
                    context.fill(Path(ellipseIn: dot), with: .color(.secondary.opacity(fade)))
                    x += spacing
                }
            case .paired:
                context.stroke(line(start, end), with: .color(.secondary.opacity(0.7)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
            case .connecting:
                context.stroke(line(start, end), with: .color(.secondary.opacity(0.5)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
                // A light travels from the iPhone or iPad (the one asking) to the Mac.
                let x = end.x - CGFloat(easeInOut(phase)) * (end.x - start.x)
                let glow = CGRect(x: x - 7 * scale, y: y - 7 * scale, width: 14 * scale, height: 14 * scale)
                context.fill(Path(ellipseIn: glow), with: .color(.accentColor.opacity(0.25)))
                let core = CGRect(x: x - 3 * scale, y: y - 3 * scale, width: 6 * scale, height: 6 * scale)
                context.fill(Path(ellipseIn: core), with: .color(.accentColor))
            case .streaming:
                var halo = context
                halo.addFilter(.blur(radius: 3 * scale))
                halo.stroke(line(start, end), with: .color(.accentColor.opacity(0.55)),
                            style: StrokeStyle(lineWidth: width * 2.5, lineCap: .round))
                context.stroke(line(start, end), with: .color(.accentColor),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
            case .attention:
                let mid = (start.x + end.x) / 2
                let gap = 9 * scale
                context.stroke(line(start, CGPoint(x: mid - gap, y: y)), with: .color(.secondary.opacity(0.6)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
                context.stroke(line(CGPoint(x: mid + gap, y: y), end), with: .color(.secondary.opacity(0.6)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
                if let mark = context.resolveSymbol(id: 0) {
                    context.draw(mark, at: CGPoint(x: mid, y: y))
                }
            }
        } symbols: {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(.white, .orange)
                .tag(0)
        }
    }

    private func line(_ a: CGPoint, _ b: CGPoint) -> Path {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        return path
    }

    private func easeInOut(_ t: Double) -> Double { t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }
}
