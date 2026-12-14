import SwiftUI

/// Liquid Glass for the receiver's floating chrome (session controls, pane bars and menus, Stage
/// Peek, the session actions card). One rule everywhere: in the Liquid Glass appearance on iOS 26,
/// a surface is system glass; in Classic, on older systems, on the Mac, and whenever Reduce
/// Transparency or Increase Contrast is on, it is exactly the Classic surface it always was.
private struct ReceiverGlassKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ClearControlGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var clearControlGlass: Bool {
        get { self[ClearControlGlassKey.self] }
        set { self[ClearControlGlassKey.self] = newValue }
    }

    /// The person chose Liquid Glass (and the system has it). Set at the app's root.
    var usesReceiverGlass: Bool {
        get { self[ReceiverGlassKey.self] }
        set { self[ReceiverGlassKey.self] = newValue }
    }
}

/// `classic` as it was, or system glass in `shape`. `tint` darkens or lightens the glass (white
/// labels over a bright desktop stay legible); `interactive` gives a pressed control the system's
/// touch response.
struct GlassBackground<S: Shape, Classic: View>: View {
    @Environment(\.usesReceiverGlass) private var usesGlass
    @Environment(\.clearControlGlass) private var clearGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    var tint: Color?
    var interactive = false
    @ViewBuilder let classic: () -> Classic

    init(shape: S, tint: Color? = nil, interactive: Bool = false, @ViewBuilder classic: @escaping () -> Classic) {
        self.shape = shape
        self.tint = tint
        self.interactive = interactive
        self.classic = classic
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 26, *), usesGlass, !reduceTransparency, contrast != .increased {
            if clearGlass {
                shape.fill(.black.opacity(0.35)).glassEffect(glass, in: shape)
            } else {
                Color.clear.glassEffect(glass, in: shape)
            }
        } else {
            classic()
        }
        #else
        classic()
        #endif
    }

    #if os(iOS)
    @available(iOS 26, *)
    private var glass: Glass {
        var glass = clearGlass ? Glass.clear : Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
    #endif
}

extension View {
    /// The pane bars' and menus' surface: Classic is ultra-thin material over a black scrim with a
    /// hairline edge; Liquid Glass is dark-tinted glass (its own edge, no hairline).
    func chromeSurface<S: InsettableShape>(_ shape: S, scrim: Double, stroke: Double = 0.18) -> some View {
        modifier(ChromeSurface(shape: shape, scrim: scrim, stroke: stroke))
    }
}

private struct ChromeSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.usesReceiverGlass) private var usesGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let scrim: Double
    let stroke: Double

    func body(content: Content) -> some View {
        if usesGlass, !reduceTransparency, contrast != .increased, Self.systemHasGlass {
            content.background(GlassBackground(shape: shape, tint: .black.opacity(scrim)) { EmptyView() })
        } else {
            content
                .background(shape.fill(.ultraThinMaterial))
                .background(shape.fill(Color.black.opacity(scrim)))
                .overlay(shape.stroke(Color.white.opacity(stroke), lineWidth: 0.6))
        }
    }

    private static var systemHasGlass: Bool {
        #if os(iOS)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }
}
