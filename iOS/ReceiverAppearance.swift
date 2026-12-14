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

struct ReceiverAppearanceModifier: ViewModifier {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @AppStorage(ReceiverAppearance.key) private var preference = ReceiverAppearance.classic

    func body(content: Content) -> some View {
        content.environment(\.usesReceiverGlass, preference.usesGlass)
            .environment(\.clearControlGlass, design == DesignExperience.unified.rawValue)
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
