import SwiftUI

enum ReceiverAppearance: String {
    case automatic, liquidGlass, classic

    static let key = "receiverAppearance"

    var usesGlass: Bool {
        if #available(iOS 26, *) { return self != .classic }
        return false
    }
}

private struct GlassAppearanceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesReceiverGlass: Bool {
        get { self[GlassAppearanceKey.self] }
        set { self[GlassAppearanceKey.self] = newValue }
    }
}

struct ReceiverAppearanceModifier: ViewModifier {
    @AppStorage(ReceiverAppearance.key) private var preference = ReceiverAppearance.automatic

    func body(content: Content) -> some View {
        content.environment(\.usesReceiverGlass, preference.usesGlass)
    }
}

struct ReceiverGlassGroup: ViewModifier {
    @Environment(\.usesReceiverGlass) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26, *), enabled, !reduceTransparency {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

struct HomeDemoButtonStyle: ViewModifier {
    let usesGlass: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *), usesGlass {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
