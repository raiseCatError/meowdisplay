import SwiftUI

/// A local illustration. Only Connect commits a choice to a device.
enum DisplayPreviewMode: String, CaseIterable, Identifiable {
    case mirror, extend

    var id: Self { self }
    var title: LocalizedStringKey { self == .mirror ? "Mirror" : "Extend" }
    var explanation: LocalizedStringKey {
        self == .mirror ? "See the same thing on both screens." : "Drag a window off your Mac onto the second screen."
    }
}

@available(macOS 14, *)
struct DisplayPreview: View {
    @Binding var mode: DisplayPreviewMode
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 10 : 16) {
            DisplayIllustration(mode: mode)
                .frame(maxWidth: compact ? 292 : 410)
            Picker("Display mode", selection: $mode) {
                ForEach(DisplayPreviewMode.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .accessibilityHint(Text("Previews the layout on two screens."))
            Text(mode.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Two adjacent desktops. In Mirror the picture and its document repeat. In Extend,
/// the document changes screens and reveals a second window underneath it.
@available(macOS 14, *)
struct DisplayIllustration: View {
    let mode: DisplayPreviewMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 360
            let mirror = mode == .mirror
            ZStack(alignment: .topLeading) {
                desktop(right: false, unit: unit)
                desktop(right: true, unit: unit)
                    .offset(x: 204 * unit, y: 20 * unit)
                // The Mac's base and the second display's home indicator.
                Capsule().fill(Color.primary.opacity(0.72))
                    .frame(width: 196 * unit, height: 5 * unit)
                    .offset(y: 119 * unit)
                Capsule().fill(.white.opacity(0.85))
                    .frame(width: 36 * unit, height: 2 * unit)
                    .offset(x: 264 * unit, y: 112 * unit)
                document(photo: false, unit: unit)
                    .offset(x: 40 * unit, y: 26 * unit)
                document(photo: true, unit: unit)
                    .offset(x: 54 * unit, y: 34 * unit)
                    .opacity(mirror ? 1 : 0)
                document(photo: true, unit: unit)
                    .scaleEffect(mirror ? 0.86 : 0.96)
                    .offset(x: (mirror ? 240 : 231) * unit, y: 34 * unit)
                Image(systemName: "cursorarrow")
                    .font(.system(size: 17 * unit, weight: .bold))
                    .foregroundStyle(.black)
                    .shadow(color: .white, radius: unit)
                    .offset(x: (mirror ? 133 : 307) * unit, y: (mirror ? 45 : 47) * unit)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: mode)
        }
        .aspectRatio(360.0 / 126, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func desktop(right: Bool, unit: CGFloat) -> some View {
        let alternate = right && mode == .extend
        let shape = RoundedRectangle(cornerRadius: (right ? 14 : 9) * unit, style: .continuous)
        return ZStack {
            LinearGradient(colors: alternate ? [Color(red: 0.22, green: 0.2, blue: 0.64), .indigo, .cyan]
                            : [Color(red: 0.10, green: 0.35, blue: 0.87), .cyan, .mint],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Ellipse().fill(.white.opacity(0.24))
                .rotationEffect(.degrees(-25)).offset(x: -20 * unit, y: 47 * unit)
            Ellipse().fill(Color.indigo.opacity(0.52))
                .rotationEffect(.degrees(24)).offset(x: 32 * unit, y: 60 * unit)
        }
        .frame(width: (right ? 156 : 180) * unit, height: (right ? 100 : 120) * unit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(scheme == .dark ? Color(white: 0.74) : Color(white: 0.16),
                                    lineWidth: (right ? 5 : 4) * unit))
        .offset(x: right ? 0 : 8 * unit)
    }

    private func document(photo: Bool, unit: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5 * unit) {
            HStack(spacing: 2 * unit) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.black.opacity(0.24)).frame(width: 3 * unit, height: 3 * unit)
                }
            }
            if photo {
                ZStack {
                    LinearGradient(colors: [Color.orange.opacity(0.62), Color.pink.opacity(0.8)],
                                   startPoint: .top, endPoint: .bottom)
                    Circle().fill(Color.white.opacity(0.92)).frame(width: 17 * unit).offset(x: 16 * unit, y: -6 * unit)
                    Ellipse().fill(Color.indigo.opacity(0.84)).offset(x: -21 * unit, y: 18 * unit)
                    Ellipse().fill(Color(red: 0.10, green: 0.16, blue: 0.42)).offset(x: 22 * unit, y: 22 * unit)
                }
                .clipShape(RoundedRectangle(cornerRadius: 3 * unit))
            } else {
                ForEach([56, 76, 68, 44], id: \.self) { length in
                    Capsule().fill(Color.indigo.opacity(length == 56 ? 0.75 : 0.22))
                        .frame(width: CGFloat(length) * unit, height: 5 * unit)
                }
            }
        }
        .padding(6 * unit)
        .frame(width: 99 * unit, height: 64 * unit, alignment: .topLeading)
        .background(.white, in: RoundedRectangle(cornerRadius: 6 * unit, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 5 * unit, y: 3 * unit)
    }
}

/// The same comparison at both ends. The caller owns the approval buttons and their safeguards.
@available(macOS 14, *)
struct PairingComparison: View {
    let name: String
    let code: String
    var repeatPairing = false
    var identityChanged = false

    var body: some View {
        VStack(spacing: 14) {
            Text(repeatPairing ? "Pair again with \(name)?" : "Pair with \(name)?")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if identityChanged {
                Label("The saved identity has changed. Cancel unless you know why.", systemImage: "exclamationmark.triangle")
                    .font(.headline)
            }
            Text(verbatim: code)
                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .environment(\.layoutDirection, .leftToRight)
                .speechSpellsOutCharacters()
                .privacySensitive()
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text("Compare all six digits. If you started pairing and the codes match, confirm on both devices. Otherwise, cancel.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}
