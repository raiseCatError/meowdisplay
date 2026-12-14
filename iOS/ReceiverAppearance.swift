import SwiftUI

/// The iPhone and iPad presentation. Classic is the existing look and stays the default;
/// Liquid Glass is opt-in and needs iOS 26. An older stored value falls back to Classic.
enum ReceiverAppearance: String {
    case classic, liquidGlass

    static let key = "receiverAppearance"

    var usesGlass: Bool {
        if #available(iOS 26, *) { return self == .liquidGlass }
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
    @AppStorage(ReceiverAppearance.key) private var preference = ReceiverAppearance.classic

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

/// Home's buttons: the system glass styles in Liquid Glass, the bordered ones in Classic.
/// Prominent is the one action a row offers (Connect, Pair, Resume).
struct ReceiverButtonStyle: ViewModifier {
    @Environment(\.usesReceiverGlass) private var usesGlass
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *), usesGlass {
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        }
    }
}

extension View {
    func receiverButtonStyle(prominent: Bool = false) -> some View {
        modifier(ReceiverButtonStyle(prominent: prominent))
    }
}
