import SwiftUI
import UIKit

// Stage Peek's floating pieces: the search pill, the Dock-like app carousel,
// the expanded window gallery (as many columns as fit) and Launchpad. Each is its
// own floating glass element over the unchanged Mac picture: no container
// panel behind them. Browsing here only reads; the Mac changes only through
// an explicit window tap (show it), "Open on Mac" or Close Window (both need control).

/// MeowDisplay blue.
let meowAccent = Color(red: 0.33, green: 0.60, blue: 1.0)

/// Translucent, softly bordered glass. Reduce Transparency: a dense, legible
/// dark surface instead of blur (still not pitch black).
struct GlassSurface<S: InsettableShape>: View {
    @Environment(\.usesReceiverGlass) private var usesGlass
    let shape: S
    /// The black layer over the material. Stage Peek passes
    /// `StagePeekLegibility.minimumScrimOpacity` so its white labels stay
    /// legible over a bright window behind.
    var scrimOpacity: Double = 0.16
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if #available(iOS 26, *), usesGlass, !reduceTransparency, contrast != .increased {
            Color.clear.glassEffect(.regular, in: shape)
                .overlay(shape.fill(Color.black.opacity(scrimOpacity)))
        } else {
            classicSurface
        }
    }

    private var classicSurface: some View {
        ZStack {
            // Increase Contrast takes the same dense surface as Reduce Transparency: the
            // label contrast then no longer depends on what the Mac shows behind it.
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(white: 0.13).opacity(0.95))
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(scrimOpacity))
            }
            shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.5 : 0.22), lineWidth: contrast == .increased ? 1 : 0.6)
        }
        .shadow(color: .black.opacity(0.30), radius: 14, x: 0, y: 6)
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S) -> some View { background(GlassSurface(shape: shape)) }
    /// Glass for controls drawn over the live Mac picture (Stage Peek), dark
    /// enough for white labels over any content (issue #121, Workstream D).
    func legibleGlass<S: InsettableShape>(_ shape: S) -> some View {
        background(GlassSurface(shape: shape, scrimOpacity: StagePeekLegibility.minimumScrimOpacity))
    }
}

// MARK: - Icons

struct MacAppIcon: View {
    @ObservedObject var model: WorkspaceModel
    let bundleID: String
    let name: String
    var size: CGFloat = 44

    var body: some View {
        // The one placeholder every app view uses until the Mac sends the icon (or has none).
        WorkspaceAppIcon(icon: model.icons[bundleID], name: name, bundleID: bundleID, size: size)
    }
}

// MARK: - Search pill

struct StagePeekSearchPill: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    var placeholder: String = String(localized: "Search apps and windows")

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.75))
            TextField(placeholder, text: $query)
                .focused(focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .foregroundStyle(.white)
                .tint(meowAccent)
                .accessibilityIdentifier("stagePeekSearch")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.7)) }
                    .accessibilityLabel("Clear Search")
            }
        }
        .font(.system(size: 16))
        .padding(.horizontal, 14)
        .frame(height: 42)
        .legibleGlass(Capsule())
        .contentShape(Capsule())
    }
}

// MARK: - Dock carousel

struct StagePeekDock: View {
    @ObservedObject var model: WorkspaceModel
    let apps: [MacAppItem]
    let selected: String?
    let onApp: (MacAppItem) -> Void
    var onDragEnded: (Bool) -> Void = { _ in }
    let onLaunchpad: () -> Void
    /// Scrolling the bar widens it to the screen's width (owner, 2026-10-31).
    @Binding var wide: Bool
    /// Pulling the bar down adds rows, up to every app (Launchpad-like); pushing up removes them.
    @Binding var rows: Int
    /// The bar's width now, and the most height its rows may take.
    var width: CGFloat = 380
    var maxHeight: CGFloat = 400
    /// Shown when a search leaves no apps.
    var noMatch: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heldAt: CGPoint = .zero
    @State private var pullBase: Int?
    @State private var scrollStart: CGFloat?

    static let cell: CGFloat = 42
    static let spacing = StagePeekDockLayout.spacing
    static let gridCell = StagePeekDockLayout.gridCell
    static let rowHeight = StagePeekDockLayout.rowHeight

    var body: some View {
        let layout = StagePeekDockLayout(apps: apps.count, width: width, maxHeight: maxHeight)
        // Grown stays a grid with names even when a search leaves fewer apps than its rows.
        let grown = rows > 1
        let shown = grown ? min(rows, layout.maxRows) : 1
        VStack(spacing: 0) {
            if let noMatch, apps.isEmpty {
                Text(noMatch).font(.footnote).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2).padding(.horizontal, 14).padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !grown {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: Self.spacing) {
                        ForEach(apps) { appButton($0) }
                        allAppsButton
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: StagePeekDockScrollKey.self, value: g.frame(in: .named("stagePeekDock")).minX)
                    })
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75), value: selected)
                }
                .coordinateSpace(name: "stagePeekDock")
                .onPreferenceChange(StagePeekDockScrollKey.self) { x in
                    // A scroll (not the first layout) widens the bar.
                    guard let start = scrollStart else { scrollStart = x; return }
                    if !wide, abs(x - start) > 6 { withAnimation(.easeOut(duration: 0.2)) { wide = true } }
                }
                .frame(height: 64)
                .simultaneousGesture(pull(layout: layout, shown: shown))
            } else {
                // A grown bar covers the gallery; choosing an app closes it, as Launchpad does.
                let grid = LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.gridCell), spacing: Self.spacing), count: layout.perRow),
                                     spacing: Self.spacing - 3) {
                    ForEach(apps) { appButton($0, named: true, collapses: true) }
                    allAppsButton
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75), value: selected)
                Group {
                    if layout.needsScroll(rows: shown) {
                        ScrollView(.vertical, showsIndicators: true) { grid }
                    } else {
                        grid
                    }
                }
                .frame(height: CGFloat(shown) * Self.rowHeight + 16, alignment: .top)
                .clipped()
                // Scrolling: a row half under the top or bottom edge fades out, so its names
                // don't read as sitting on the next row's icons (owner's screenshot, 2026-11-15).
                .mask { edgeFade(height: CGFloat(shown) * Self.rowHeight + 16, scrolls: layout.needsScroll(rows: shown)) }
            }
            grabber(layout: layout, shown: shown)
        }
        .legibleGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: shown)
    }

    private func edgeFade(height: CGFloat, scrolls: Bool) -> some View {
        let f = scrolls ? min(10 / max(height, 1), 0.2) : 0
        return LinearGradient(stops: [.init(color: scrolls ? .clear : .black, location: 0), .init(color: .black, location: f),
                                      .init(color: .black, location: 1 - f), .init(color: scrolls ? .clear : .black, location: 1)],
                              startPoint: .top, endPoint: .bottom)
    }

    /// The handle under the bar: pull it down for more rows, up for fewer; a tap shows every app
    /// or goes back to one row.
    private func grabber(layout: StagePeekDockLayout, shown: Int) -> some View {
        Capsule().fill(Color.white.opacity(0.45)).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity).frame(height: 22)
            .contentShape(Rectangle())
            .gesture(pull(layout: layout, shown: shown))
            .onTapGesture {
                wide = true
                rows = layout.nextStop(after: shown)
            }
            .accessibilityElement()
            .accessibilityLabel(shown >= layout.maxRows ? String(localized: "Show One Row of Apps") : String(localized: "Show More Apps"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { wide = true; rows = layout.nextStop(after: shown) }
            .accessibilityIdentifier("stagePeekDockHandle")
    }

    private func pull(layout: StagePeekDockLayout, shown: Int) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard abs(v.translation.height) > abs(v.translation.width) * 1.2 else { return }
                let base = pullBase ?? shown
                if pullBase == nil { pullBase = shown }
                if !wide { wide = true }
                let target = layout.rows(from: base, pulled: v.translation.height)
                if target != rows { rows = target; UISelectionFeedbackGenerator().selectionChanged() }
            }
            .onEnded { v in
                pullBase = nil
                // A swipe up from the bottom edge puts the bar back into compact mode (owner, 2026-10-31).
                if StagePeekDockLayout.collapses(pulled: v.translation.height, predicted: v.predictedEndTranslation.height, rows: rows) {
                    rows = 1
                    wide = false
                }
            }
    }

    private var allAppsButton: some View {
        Button(action: onLaunchpad) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.cell, height: Self.cell)
                .background(Circle().fill(Color.white.opacity(0.16)))
                .padding(.bottom, 7)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("All Apps")
        .accessibilityIdentifier("stagePeekLaunchpad")
    }

    private func appButton(_ app: MacAppItem, named: Bool = false, collapses: Bool = false) -> some View {
        let isSelected = selected == app.bundleID
        let choose = {
            if collapses { rows = 1; wide = false }
            onApp(app)
        }
        return Button(action: choose) {
            VStack(spacing: 3) {
                MacAppIcon(model: model, bundleID: app.bundleID, name: app.name, size: Self.cell)
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(meowAccent, lineWidth: isSelected ? 2.5 : 0).padding(-3))
                    .scaleEffect(isSelected && !reduceMotion ? 1.1 : 1)
                Circle().fill(Color.white.opacity(app.running ? 0.85 : 0)).frame(width: 4, height: 4)
                if named {
                    // Grown bar: the name under the icon, as in Launchpad (owner, 2026-10-31).
                    Text(app.name).font(.caption2).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
                        .frame(width: Self.gridCell)
                        .accessibilityHidden(true)   // the button is already labelled with it
                }
            }
        }
        .buttonStyle(.plain)
        // Tap picks it; press, hold and move drags the app onto a pane.
        .overlay(GeometryReader { g in
            StagePeekCardGestures.app(app, model: model, heldAt: $heldAt, origin: g.frame(in: .global).origin,
                                      onTap: choose, onDragEnded: onDragEnded)
        })
        .onAppear { model.requestIcons([app.bundleID]) }
        .accessibilityLabel(app.name)
        .accessibilityValue(app.running ? (app.windowCount == 1 ? String(localized: "Running, 1 window")
                                           : String(localized: "Running, \(app.windowCount) windows"))
                                        : String(localized: "Not running"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("stagePeekDockApp")
    }
}

private struct StagePeekDockScrollKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Cards

struct StagePeekRestoreButton: View {
    @ObservedObject var model: WorkspaceModel
    let window: CatalogWindowItem

    var body: some View {
        if let action = model.minimizedWindowAction(window) {
            Button { model.showMinimizedWindow(window) } label: {
                Image(systemName: action == .show ? "macwindow" : "hand.raised")
                    .font(.caption.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(.black.opacity(0.65), in: Circle())
            .accessibilityLabel(Text(action.title))
            .accessibilityIdentifier("stagePeekShowOnMac")
        }
    }
}

struct StagePeekWindowCard: View {
    @ObservedObject var model: WorkspaceModel
    let window: CatalogWindowItem
    let inTile: Bool
    let current: Bool
    var closing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07))
                preview
                    .padding(6)
                MacAppIcon(model: model, bundleID: window.bundleID, name: window.app, size: 28)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .offset(x: -4, y: 6)
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay(alignment: .topTrailing) { badges.padding(6) }
            .overlay {
                if closing {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.55))
                        VStack(spacing: 6) {
                            ProgressView().tint(.white)
                            Text("Closing…").font(.caption.weight(.semibold)).foregroundStyle(.white)
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(current ? meowAccent : Color.white.opacity(0.14), lineWidth: current ? 2.5 : 0.6))
            Text(window.title.isEmpty ? window.app : window.title)
                .font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.leading, 26)
            Text(window.app).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                .padding(.leading, 26)
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.title.isEmpty ? window.app : window.title), \(window.app)")
        .accessibilityValue(closing ? String(localized: "Closing")
                            : inTile ? String(localized: "Showing in a tile") : (window.pausedSpoken ?? ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("galleryWindowCard")
    }

    @ViewBuilder private var preview: some View {
        if let cg = model.thumbnails[window.id] {
            Image(decorative: cg, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(model.staleThumbnails.contains(window.id) ? 0.75 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                MacAppIcon(model: model, bundleID: window.bundleID, name: window.app, size: 40)
                if !model.unavailableThumbnails.contains(window.id) { ProgressView().controlSize(.small).tint(.white) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if let paused = window.pausedBadge { badge(paused, window.minimized ? "minus.square" : "sidebar.left") }
            if inTile { badge(String(localized: "In Tile"), "rectangle.split.2x1") }
        }
    }

    private func badge(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

struct StagePeekDisplayCard: View {
    @ObservedObject var model: WorkspaceModel
    let display: CatalogDisplayItem
    let current: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07))
                if let cg = model.displayThumbnails[display.id] {
                    Image(decorative: cg, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).padding(6)
                } else {
                    Image(systemName: "display").font(.system(size: 34)).foregroundStyle(.white.opacity(0.8))
                }
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(current ? meowAccent : Color.white.opacity(0.14), lineWidth: current ? 2.5 : 0.6))
            Label(display.isMain ? String(localized: "Full Desktop") : display.name, systemImage: "display")
                .font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            Text(display.isMain ? display.name : (display.isVirtual ? String(localized: "Extended display") : String(localized: "Display")))
                .font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display.isMain ? String(localized: "Full Desktop, \(display.name)") : display.name)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Display arrangement map

/// One real display in the arrangement map: its thumbnail filling a small rounded rectangle at the
/// display's place in the Mac's arrangement. The gallery adds the gestures (as for the grid's cards).
private struct StagePeekArrangementDisplayTile: View {
    let thumbnail: CGImage?
    let name: String
    let label: String
    let isMain: Bool
    let isMirrored: Bool
    let current: Bool
    let showsName: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape.fill(Color(white: 0.08))
            .overlay { picture }
            // The menu bar's cue: the main display.
            .overlay(alignment: .top) { if isMain { Rectangle().fill(Color.white.opacity(0.55)).frame(height: 3) } }
            .overlay(alignment: .bottomLeading) { if showsName { caption } }
            .overlay(alignment: .topTrailing) { if isMirrored { mirroredBadge } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(current ? meowAccent : Color.white.opacity(0.18), lineWidth: current ? 2.5 : 0.6))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    @ViewBuilder private var picture: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
        }
    }

    private var caption: some View {
        Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.5))
    }

    private var mirroredBadge: some View {
        Text("Mirrored").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.black.opacity(0.6), in: Capsule())
            .padding(5)
    }
}

/// A MeowDisplay virtual display in the arrangement map: this device's own, or another MeowDisplay
/// screen. Never captured, never tappable; only a dashed outline that keeps the arrangement honest.
/// The full-screen overview draws the same tile.
struct StagePeekArrangementPlaceholderTile: View {
    let kind: DisplayArrangementLayout.Tile.Kind
    let size: CGSize

    private var symbol: String {
        switch kind {
        case .thisDevice: return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        default: return "rectangle.on.rectangle"
        }
    }

    private var title: String {
        switch kind {
        case .thisDevice:
            return UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "This iPad") : String(localized: "This iPhone")
        default: return String(localized: "MeowDisplay")
        }
    }

    private var accessibilityText: String {
        kind == .thisDevice ? String(localized: "This device's extended display") : String(localized: "Another MeowDisplay screen")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape.fill(Color.white.opacity(0.04))
            .overlay(shape.strokeBorder(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .overlay { content }
            // Not tappable, but a tap here must not fall through to the gallery's empty-space
            // tap (which closes the peek): the placeholder is part of the map, not empty space.
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var content: some View {
        if size.height >= 24 {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: size.height >= 56 ? 20 : 13))
                if size.height >= 44 { Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1) }
            }
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(4)
        }
    }
}

// MARK: - Expanded gallery

private struct ExtendedDisplaySetup: View {
    @ObservedObject var model: WorkspaceModel
    let size: CGSize
    let scale: CGFloat
    @State private var shape = ExtendDisplayShape.automatic
    @State private var desktopSize = ExtendDesktopSize.standard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Aspect Ratio", selection: $shape) {
                    Text("Match Receiver").tag(ExtendDisplayShape.automatic)
                    Text(ExtendDisplayShape.r16x10.title).tag(ExtendDisplayShape.r16x10)
                    Text(ExtendDisplayShape.r16x9.title).tag(ExtendDisplayShape.r16x9)
                    Text(ExtendDisplayShape.r4x3.title).tag(ExtendDisplayShape.r4x3)
                }
                Picker("Resolution", selection: $desktopSize) {
                    Text("Automatic").tag(ExtendDesktopSize.standard)
                    Text(ExtendDesktopSize.larger.title).tag(ExtendDesktopSize.larger)
                    Text(ExtendDesktopSize.largest.title).tag(ExtendDesktopSize.largest)
                }
                Text("The Mac adds the display as a tab. The display stays available while this Window session is connected.")
                    .font(.footnote).foregroundStyle(.secondary)
                if model.extendedDisplayBusy {
                    ProgressView("Adding Extended Display…")
                }
                if let notice = model.extendedDisplayNotice { Text(notice).foregroundStyle(.secondary) }
            }
            .navigationTitle("Add Extended Display")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.extendedDisplayBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        model.requestExtendedDisplay(size: size, scale: scale,
                                                     shape: shape, desktopSize: desktopSize)
                    }
                    .disabled(model.extendedDisplayBusy || model.controlState() != .allowed)
                }
            }
        }
        .interactiveDismissDisabled(model.extendedDisplayBusy)
        .onChange(of: model.extendedDisplayBusy) { busy in
            if !busy, model.extendedDisplayNotice == nil, model.extendedDisplayID != nil { dismiss() }
        }
    }
}

struct StagePeekGallery: View {
    @ObservedObject var model: WorkspaceModel
    let query: String
    let appFilter: MacAppItem?
    let inputAllowed: Bool
    let width: CGFloat
    let topInset: CGFloat
    let onWindow: (CatalogWindowItem) -> Void
    let onDisplay: (CatalogDisplayItem) -> Void
    let onAddDisplayFromMirror: (CatalogDisplayItem, Bool) -> Void
    let onApp: (MacAppItem) -> Void
    let onAddTile: (CatalogWindowItem) -> Void
    var onAddOverviewTab: (() -> Void)?
    /// A card was dropped (or the drag ended): the peek decides whether to close.
    var onDragEnded: (Bool) -> Void = { _ in }
    /// Search the Mac's approved folders for the query (Remote Finder), when the Mac offers it.
    var onSearchFiles: ((String) -> Void)?
    /// The peek's edge: a sideways flick toward it (off the cards) compacts the gallery.
    var edge: StagePeekEdge = .left
    var onCompact: () -> Void = {}
    /// A tap on empty space (between and around the cards) closes the peek, as on the Mac.
    var onEmptyTap: () -> Void = {}
    /// The gallery's visible height (Spatial Overview pages fill it).
    var height: CGFloat = 600
    /// Open as Floating Window (nil: not offered).
    var onFloat: ((CatalogWindowItem) -> Void)?
    /// Open Fullscreen for the app shown (its header, its empty state; nil: not offered).
    var onFullscreen: ((MacAppItem) -> Void)? = nil
    var receiverSize: CGSize = .zero
    @AppStorage(StagePeekExpandedLayout.storageKey) private var expandedLayout = StagePeekExpandedLayout.gallery.rawValue
    @State private var spatialPage = 0
    @State private var visible: [UInt32] = []
    @State private var showDisplayOverview = false
    @Environment(\.controlRequest) private var controlRequest
    /// The card showing its Close Window button (swiped left), and a swipe in progress.
    @State private var revealed: UInt32?
    @State private var swipe: (id: UInt32, dx: CGFloat)?
    /// The card lifted by a hold, and the point the hold began (window coordinates).
    @State private var held: UInt32?
    @State private var heldAt: CGPoint = .zero
    @State private var menuWindow: CatalogWindowItem?
    @State private var confirmClose: CatalogWindowItem?
    @State private var cardGestureClock = CardGestureClock()
    /// The arrangement the Arrange… editor opened with (nil: closed).
    @State private var arrangeOverview: DisplayOverviewModel?
    @State private var showExtendedDisplaySetup = false
    @State private var confirmRemoveExtendedDisplay = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @ScaledMetric(relativeTo: .footnote) private var textScale: CGFloat = 1
    /// The width the gallery actually has on screen. `width` is what the peek offers; inside a
    /// narrower container (an extended display's pane, a split view) laying out to `width` made
    /// the content wider than the screen and cut text off at both edges (2.2 QA).
    @State private var measuredWidth: CGFloat?

    static let revealWidth: CGFloat = 96

    private var layoutWidth: CGFloat { min(width, measuredWidth ?? width) }

    /// As many columns as fit at a readable size; phones and narrow split views two at most.
    private var columnCount: Int {
        StagePeekGalleryLayout.columns(width: layoutWidth, compactSize: horizontalSize == .compact || verticalSize == .compact,
                                       textScale: textScale)
    }

    private var allWindows: [CatalogWindowItem] { model.catalog?.windows ?? [] }
    private var tiled: Set<UInt32> { Set(model.layout.tiles.values.compactMap { $0.source?.windowID }) }

    var body: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: StagePeekGalleryLayout.spacing, alignment: .top), count: columnCount)
        let results = WorkspaceSearch.search(query, apps: model.apps, windows: allWindows)
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: topInset)
                // Close buttons on the cards need control and are hidden without it. An app with no
                // windows offers its own Request Control (Open on Mac).
                if !inputAllowed, model.canCloseWindows,
                   !(appFilter.map { a in !allWindows.contains { $0.bundleID == a.bundleID } } ?? false) {
                    MoreActionsNeedControl(detail: String(localized: "Request Control for more actions, like closing windows."))
                }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !results.apps.isEmpty {
                        sectionTitle(String(localized: "Applications"))
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) { ForEach(results.apps.prefix(30)) { appChip($0) } }.padding(.horizontal, 2)
                        }
                    }
                    sectionTitle(String(localized: "Windows"))
                    if results.windows.isEmpty {
                        emptyText(results.apps.isEmpty ? String(localized: "No apps or windows match “\(query)”.") : String(localized: "No open windows match."))
                    } else {
                        grid(results.windows, cols)
                    }
                    if let onSearchFiles {
                        sectionTitle(String(localized: "Files"))
                        Button { onSearchFiles(query) } label: {
                            HStack(spacing: 10) {
                                kindIcon(.folder, size: 26)
                                Text("Search files on \(model.hostName) for “\(query)”").lineLimit(2)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .legibleGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                } else if let app = appFilter {
                    let windows = allWindows.filter { $0.bundleID == app.bundleID }
                    appHeader(app, count: windows.count)
                    if windows.isEmpty { emptyApp(app) } else { windowsView(windows, cols) }
                } else {
                    if let displays = model.catalog?.displays, !displays.isEmpty {
                        displaysHeader(displays)
                        if model.overviewTabTarget != nil, let onAddOverviewTab {
                            Button(action: onAddOverviewTab) {
                                Label("Add Overview as Tab", systemImage: "rectangle.on.rectangle")
                            }
                            .accessibilityHint("Shows the live Mac displays as a tab in the current pane.")
                            .accessibilityIdentifier("displayOverviewAddAsTab")
                        }
                        displaysSection(displays, cols)
                    }
                    if model.windowMode, model.extendedDisplaySupported, receiverSize.width > 0 {
                        extendedDisplayAction
                    }
                    if model.windowMode, model.workspaceTrackpadSupported {
                        Button { model.addTrackpadTab() } label: {
                            Label("Add Trackpad", systemImage: "trackpad")
                        }
                        .accessibilityIdentifier("stagePeekAddTrackpad")
                    }
                    sectionTitle(String(localized: "Windows"))
                    if allWindows.isEmpty {
                        emptyText(model.catalog?.unavailable == true ? String(localized: "The Mac can't list its windows right now.")
                                  : (model.catalog == nil ? String(localized: "Loading windows…") : String(localized: "No windows are open on the Mac.")))
                    } else {
                        windowsView(allWindows, cols)
                    }
                }
                Color.clear.frame(height: 16)
            }
            // Exactly the room there is: a wide child can't push the page past the edges.
            .frame(width: max(layoutWidth - 40, 0), alignment: .topLeading)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            // Behind the cards: only a tap on empty space lands here (owner, 2026-10-31).
            .background(Color.white.opacity(0.001).onTapGesture { if model.drag == nil { onEmptyTap() } })
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { measuredWidth = g.size.width }
                .onChange(of: g.size.width) { measuredWidth = $0 }
        })
        .modifier(ReceiverGlassGroup())
        .scrollDismissesKeyboard(.interactively)
        .scrollDisabled(model.drag != nil)
        // A sideways flick toward the peek's edge compacts the gallery: not one that swiped
        // or held a card (those are the card's).
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
            guard !cardGestureClock.recent, model.drag == nil else { return }
            let toward = edge == .left ? -v.translation.width : v.translation.width
            if toward > 90, toward > abs(v.translation.height) * 1.5 { onCompact() }
        })
        .onChange(of: visible) { model.thumbnailPriority = $0 }
        .modifier(DisplayOverviewPresentation(isPresented: $showDisplayOverview, model: model, onShowInPane: onDisplay,
                                              onAddAsNewPane: { d in
                                                  if model.canAddDisplayFromMirror(d) { onAddDisplayFromMirror(d, false) }
                                                  else { onAddTile(model.displayWindow(d)) }
                                              }))
        .onChange(of: model.closingWindows) { closing in if let r = revealed, closing.contains(r) { revealed = nil } }
        .confirmationDialog(menuWindow.map { $0.title.isEmpty ? $0.app : $0.title } ?? "",
                            isPresented: Binding(get: { menuWindow != nil }, set: { if !$0 { menuWindow = nil } }),
                            titleVisibility: .visible, presenting: menuWindow) { w in
            Button("Show in Pane") { onWindow(w) }
            if canFloat(w) { Button("Open as Floating Window") { float(w) } }
            if model.canAddTile, !tiled.contains(w.id) { Button("Add as New Pane") { onAddTile(w) } }
            if model.canCloseWindows { Button("Close Window on Mac", role: .destructive) { model.closeWindow(w) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(confirmClose.map { String(localized: "Close “\($0.title.isEmpty ? $0.app : $0.title)” on the Mac?") } ?? "",
                            isPresented: Binding(get: { confirmClose != nil }, set: { if !$0 { confirmClose = nil } }),
                            titleVisibility: .visible, presenting: confirmClose) { w in
            Button("Close Window", role: .destructive) { model.closeWindow(w) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only this window closes; its app keeps running. If it has unsaved changes, the app asks on the Mac.")
        }
        .modifier(DisplayArrangementEditorPresentation(model: model, overview: $arrangeOverview))
        .sheet(isPresented: $showExtendedDisplaySetup) {
            ExtendedDisplaySetup(model: model, size: receiverSize, scale: displayScale)
        }
        .confirmationDialog("Remove Extended Display?", isPresented: $confirmRemoveExtendedDisplay) {
            Button("Remove Extended Display", role: .destructive) { model.removeExtendedDisplay() }
        }
    }

    private var extendedDisplayAction: some View {
        VStack(alignment: .leading, spacing: 6) {
            if inputAllowed {
                if model.extendedDisplayID != nil {
                    Button(role: .destructive) { confirmRemoveExtendedDisplay = true } label: {
                        Label("Remove Extended Display…", systemImage: "minus.rectangle")
                    }
                } else {
                    Button { showExtendedDisplaySetup = true } label: {
                        Label("Add Extended Display", systemImage: "plus.rectangle")
                    }
                    .accessibilityIdentifier("stagePeekAddExtendedDisplay")
                }
            } else {
                MoreActionsNeedControl(detail: String(localized: "Request control to add an extended display."))
            }
            if model.extendedDisplayBusy, !showExtendedDisplaySetup { ProgressView() }
            if let notice = model.extendedDisplayNotice, !showExtendedDisplaySetup {
                Text(notice).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(model.extendedDisplayBusy)
    }

    /// The Mac's displays: in their real arrangement when the Mac sent it for two or more of them,
    /// otherwise (one display, or an older Mac) the grid of cards.
    @ViewBuilder private func displaysSection(_ displays: [CatalogDisplayItem], _ cols: [GridItem]) -> some View {
        if let overview = arrangementOverview(displays) {
            arrangementMap(overview, displays)
        } else {
            displayGrid(displays, cols)
        }
        if !model.windowMode, model.mirroring() {
            ForEach(displays.filter { model.canAddDisplayFromMirror($0) }) { display in
                Menu {
                    Button { onDisplay(display) } label: {
                        Label("Switch Current Mirror Source", systemImage: "display")
                    }
                    if model.canSplitDesktop {
                        Button { onAddDisplayFromMirror(display, false) } label: {
                            Label("Add as New Pane", systemImage: "rectangle.split.2x1")
                        }
                    }
                    Button { onAddDisplayFromMirror(display, true) } label: {
                        Label("Add as Tab", systemImage: "rectangle.on.rectangle")
                    }
                } label: {
                    Label(display.name, systemImage: "ellipsis.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityHint("Switch Mirror or keep both displays in Window view.")
                .accessibilityIdentifier("stagePeekMirrorDisplayActions-\(display.id)")
            }
        }
    }

    /// The arrangement to draw, or nil when the section shows the card grid instead.
    private func arrangementOverview(_ displays: [CatalogDisplayItem]) -> DisplayOverviewModel? {
        let overview = DisplayOverviewModel(catalog: displays)
        return overview.drawnDisplays.count >= 2 && overview.hasArrangement ? overview : nil
    }

    /// The section title. With the arrangement map it also carries Overview (the full-screen
    /// overview) and, when the Mac offers display arrangement and this device has control,
    /// Arrange… (the Mac also asks its owner every time).
    private func displaysHeader(_ displays: [CatalogDisplayItem]) -> some View {
        let overview = arrangementOverview(displays)
        // One row when the actions fit beside the title, else the actions on their own row: on the
        // Duo's narrow column they wrapped into stacks and broke "Overview" mid-word (9000088).
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                sectionTitle(String(localized: "Displays"))
                Spacer(minLength: 8)
                if let overview { displaysHeaderActions(overview) }
            }
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle(String(localized: "Displays"))
                if let overview {
                    HStack(spacing: 16) { displaysHeaderActions(overview) }
                }
            }
            // Very narrow: one action per line, never past the edges.
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle(String(localized: "Displays"))
                if let overview {
                    VStack(alignment: .leading, spacing: 10) { displaysHeaderActions(overview) }
                }
            }
        }
    }

    @ViewBuilder
    private func displaysHeaderActions(_ overview: DisplayOverviewModel) -> some View {
        if inputAllowed, model.canArrangeDisplays {
            Button { arrangeOverview = overview } label: {
                Text("Arrange (Beta)…").font(.subheadline.weight(.semibold))
                    .lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(meowAccent)
            .accessibilityHint(Text("Move the Mac's displays. The Mac asks before anything changes."))
            .accessibilityIdentifier("displayArrangeButton")
        }
        if model.offersOverviewPane {
            // Every display at once, live, as one pane (one per layout: an Overview pane
            // already there is selected).
            Button { onAddTile(model.overviewWindow) } label: {
                Text("Add as Pane").font(.subheadline.weight(.semibold))
                    .lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(meowAccent)
            .accessibilityLabel(Text("Add Overview as Pane"))
            .accessibilityHint(Text("Shows every display in one pane, controlled like a trackpad."))
            .accessibilityIdentifier("displayOverviewAddAsPane")
        }
        Button { showDisplayOverview = true } label: {
            Label("Overview (Beta)", systemImage: "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.5), radius: 2)
                .lineLimit(1).fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("displayOverviewButton")
    }

    private func displayGrid(_ displays: [CatalogDisplayItem], _ cols: [GridItem]) -> some View {
        LazyVGrid(columns: cols, spacing: 16) {
            ForEach(displays) { d in
                let source = model.displayWindow(d)
                StagePeekDisplayCard(model: model, display: d,
                                     current: model.windowMode ? model.containsDisplayView(d) : model.desktopDisplay?.id == d.id)
                    .scaleEffect(held == source.id ? 1.04 : 1)
                    // The desktop is a pane source too: hold and drag it onto a pane.
                    .overlay(cardGestures(source, onTap: { onDisplay(d) }, swipe: false))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onDisplay(d) }
                    .accessibilityAction(named: model.mirroring() ? Text("Switch Current Mirror Source") : Text("Show in Pane")) { onDisplay(d) }
            }
        }
    }

    /// The arrangement map: a read-only navigation aid. Real displays take the grid card's gestures;
    /// placeholders (this device's screen, other MeowDisplay screens) take none.
    private func arrangementMap(_ overview: DisplayOverviewModel, _ displays: [CatalogDisplayItem]) -> some View {
        // The section's width: the gallery's less its horizontal padding (as the spatial layout does).
        let mapWidth = max(layoutWidth - 40, 100)
        let mapHeight = DisplayArrangementLayout.height(forWidth: mapWidth, model: overview)
        return GeometryReader { g in
            let tiles = DisplayArrangementLayout.tiles(for: overview, in: g.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(tiles, id: \.id) { tile in arrangementTile(tile, displays) }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .frame(height: mapHeight)
    }

    @ViewBuilder private func arrangementTile(_ tile: DisplayArrangementLayout.Tile, _ displays: [CatalogDisplayItem]) -> some View {
        switch tile.kind {
        case .display:
            if let d = displays.first(where: { $0.id == tile.id }) { arrangementDisplayTile(tile, d) }
        case .thisDevice, .otherMeow:
            StagePeekArrangementPlaceholderTile(kind: tile.kind, size: tile.rect.size)
                .frame(width: tile.rect.width, height: tile.rect.height)
                .offset(x: tile.rect.minX, y: tile.rect.minY)
        }
    }

    private func arrangementDisplayTile(_ tile: DisplayArrangementLayout.Tile, _ d: CatalogDisplayItem) -> some View {
        let source = model.displayWindow(d)
        let mirrored = tile.mirrorCount > 1
        let name = d.isMain ? String(localized: "Full Desktop, \(d.name)") : d.name
        return StagePeekArrangementDisplayTile(
            thumbnail: model.displayThumbnails[d.id], name: d.name,
            label: mirrored ? String(localized: "\(name), mirrored") : name,
            isMain: tile.isMain, isMirrored: mirrored,
            current: model.windowMode ? model.containsDisplayView(d) : model.desktopDisplay?.id == d.id,
            showsName: tile.rect.height >= 28)
            .frame(width: tile.rect.width, height: tile.rect.height)
            .scaleEffect(held == source.id ? 1.04 : 1)
            // The desktop is a pane source too: hold and drag it onto a pane.
            .overlay(cardGestures(source, onTap: { onDisplay(d) }, swipe: false))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onDisplay(d) }
            .accessibilityAction(named: model.mirroring() ? Text("Switch Current Mirror Source") : Text("Show in Pane")) { onDisplay(d) }
            .offset(x: tile.rect.minX, y: tile.rect.minY)
    }

    /// In Window view, or over the mirrored desktop; never offered in Extend (see `canOpenFloats`).
    private func canFloat(_ w: CatalogWindowItem) -> Bool {
        onFloat != nil && model.canOpenFloats && !WorkspaceSource.isDisplayKey(w.id)
    }

    /// Floats `w`. From Mirror it floats over the mirrored desktop straight away (Window view
    /// starts underneath, as when a window is dropped onto the desktop).
    private func float(_ w: CatalogWindowItem) {
        onFloat?(w)
    }

    /// The window list in the chosen expanded layout (search results always use the grid).
    @ViewBuilder private func windowsView(_ windows: [CatalogWindowItem], _ cols: [GridItem]) -> some View {
        if expandedLayout == StagePeekExpandedLayout.spatial.rawValue { spatial(windows) } else { grid(windows, cols) }
    }

    /// Spatial Overview: each window at its shape and relative size, packed in rows; pages when
    /// they can't all be comfortably tappable. Same gestures as the grid's cards.
    private func spatial(_ windows: [CatalogWindowItem]) -> some View {
        let size = CGSize(width: max(layoutWidth - 40, 120), height: max(height - 110, 220))
        let placements = SpatialOverviewLayout.layout(windows.map { .init(width: Double($0.width), height: Double($0.height)) }, in: size)
        let pages = (placements.map(\.page).max() ?? 0) + 1
        return TabView(selection: $spatialPage) {
            ForEach(0..<pages, id: \.self) { page in
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(Array(zip(windows, placements)).filter { $0.1.page == page }, id: \.0.id) { w, p in
                        spatialCard(w).frame(width: p.rect.width, height: p.rect.height).offset(x: p.rect.minX, y: p.rect.minY)
                    }
                }
                .frame(width: size.width, height: size.height)
                .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: pages > 1 ? .always : .never))
        .frame(width: size.width, height: size.height + (pages > 1 ? 24 : 0))
        .onChange(of: windows.count) { _ in spatialPage = min(spatialPage, max(pages - 1, 0)) }
    }

    private func spatialCard(_ w: CatalogWindowItem) -> some View {
        let closing = model.closingWindows.contains(w.id)
        let current = model.currentWindowID == w.id && model.windowMode
        return ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08))
            if let cg = model.thumbnails[w.id] {
                Image(decorative: cg, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .opacity(model.staleThumbnails.contains(w.id) || closing ? 0.6 : 1)
            } else {
                MacAppIcon(model: model, bundleID: w.bundleID, name: w.app, size: 32).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(w.title.isEmpty ? w.app : w.title).font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color.black.opacity(0.55), in: Capsule()).padding(5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(current ? meowAccent : (tiled.contains(w.id) ? Color.white.opacity(0.6) : Color.white.opacity(0.18)), lineWidth: current ? 2.5 : 1))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
        .scaleEffect(held == w.id ? 1.04 : 1)
        .overlay(cardGestures(w, onTap: { onWindow(w) }, swipe: false))
        .overlay(alignment: .topLeading) {
            if model.canCloseWindows, inputAllowed, !closing {
                Button { confirmClose = w } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(Circle().fill(Color.black.opacity(0.6)))
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain).offset(x: -8, y: -8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(w.title.isEmpty ? w.app : w.title), \(w.app)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onWindow(w) }
        .accessibilityAction(named: "Add as New Pane") { if model.canAddTile, !tiled.contains(w.id) { onAddTile(w) } }
        .accessibilityAction(named: "Open as Floating Window") { if canFloat(w) { float(w) } }
        .accessibilityAction(named: "Close Window") { if model.canCloseWindows { confirmClose = w } }
        .accessibilityIdentifier("spatialWindowCard")
        .overlay(alignment: .topTrailing) { StagePeekRestoreButton(model: model, window: w) }
    }

    private func grid(_ windows: [CatalogWindowItem], _ cols: [GridItem]) -> some View {
        LazyVGrid(columns: cols, spacing: 16) {
            ForEach(windows) { w in windowCell(w) }
        }
    }

    /// One window card: tap shows it, hold lifts it (drag to a pane, or lift in place for its
    /// menu), a swipe left reveals Close Window, and the X asks before closing.
    private func windowCell(_ w: CatalogWindowItem) -> some View {
        let closable = model.canCloseWindows
        let dx = swipe?.id == w.id ? swipe!.dx : (revealed == w.id ? -Self.revealWidth : 0)
        let closing = model.closingWindows.contains(w.id)
        let name = w.title.isEmpty ? w.app : w.title
        return ZStack(alignment: .trailing) {
            if dx < -1 {
                closeAction(w, width: min(-dx, Self.revealWidth + 40))
            }
            StagePeekWindowCard(model: model, window: w, inTile: tiled.contains(w.id),
                                current: model.currentWindowID == w.id && model.windowMode, closing: closing)
                .accessibilityAction { onWindow(w) }
                .accessibilityAction(named: "Show in Pane") { onWindow(w) }
                .accessibilityAction(named: "Add as New Pane") { if model.canAddTile, !tiled.contains(w.id) { onAddTile(w) } }
                .accessibilityAction(named: "Open as Floating Window") { if canFloat(w) { float(w) } }
                .accessibilityAction(named: "Close Window") { if closable { confirmClose = w } }
                .scaleEffect(held == w.id ? 1.04 : 1)
                .overlay(cardGestures(w, onTap: { onWindow(w) }, swipe: closable && !closing))
                .overlay(alignment: .topLeading) {
                    if closable, inputAllowed, !closing, dx == 0 {
                        Button { confirmClose = w } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6))
                                .frame(width: 40, height: 40)   // a comfortable target, drawn small
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: -6, y: -6)
                        .accessibilityLabel("Close Window \(name)")
                    }
                }
                .offset(x: dx)
        }
        .overlay(alignment: .bottomTrailing) {
            if dx == 0 { StagePeekRestoreButton(model: model, window: w) }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: revealed)
        .onAppear { if !visible.contains(w.id) { visible.append(w.id) } }
        .onDisappear { visible.removeAll { $0 == w.id }; if revealed == w.id { revealed = nil } }
    }

    /// The red Close Window button a swipe left reveals. Without control it explains instead.
    private func closeAction(_ w: CatalogWindowItem, width: CGFloat) -> some View {
        Button {
            revealed = nil
            if inputAllowed { model.closeWindow(w) } else { controlRequest?.request() }   // never closes after a grant by itself
        } label: {
            VStack(spacing: 4) {
                Image(systemName: inputAllowed ? "xmark.square" : "lock").font(.system(size: 18, weight: .semibold))
                Text(inputAllowed ? String(localized: "Close Window") : (controlRequest?.gatedLabel ?? String(localized: "Needs Control")))
                    .font(.caption2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
            }
            .foregroundStyle(.white)
            .frame(width: max(width - 8, 0))
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(inputAllowed ? Color.red : Color.gray))
        }
        .buttonStyle(.plain)
        .opacity(min(1, width / 60))
        .accessibilityLabel(inputAllowed ? String(localized: "Close Window") : String(localized: "Close Window needs control. Request Control"))
    }

    /// The UIKit gestures for one card (they share each touch with the scroll view).
    private func cardGestures(_ w: CatalogWindowItem, onTap: @escaping () -> Void, swipe swipeEnabled: Bool) -> some View {
        GeometryReader { g in cardGestures(w, onTap: onTap, swipe: swipeEnabled, origin: g.frame(in: .global).origin) }
    }

    private func cardGestures(_ w: CatalogWindowItem, onTap: @escaping () -> Void, swipe swipeEnabled: Bool, origin: CGPoint) -> StagePeekCardGestures {
        StagePeekCardGestures(
            onTap: {
                guard model.drag == nil else { return }
                // A tap while a Close Window button shows only puts the card back.
                if revealed != nil { revealed = nil; return }
                onTap()
            },
            onHold: { p in
                cardGestureClock.mark()
                revealed = nil
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { held = w.id }
                heldAt = p
            },
            onHoldMove: { p in
                cardGestureClock.mark()
                if model.drag == nil {
                    // Moving after the hold drags the card: over a pane, an edge splits, the
                    // middle replaces, its labels add a tab. Cancel (or nowhere) changes nothing.
                    guard hypot(p.x - heldAt.x, p.y - heldAt.y) > StagePeekCardGestures.Coordinator.moveSlop else { return }
                    model.beginDrag(.window(w), at: p)
                } else {
                    model.moveDrag(to: p)
                }
            },
            onHoldEnd: { p, moved in
                cardGestureClock.mark()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { held = nil }
                if model.drag != nil {
                    model.moveDrag(to: p)
                    let dropped = model.endDrag()
                    if dropped { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7) }
                    onDragEnded(dropped)
                } else if !moved, allWindows.contains(where: { $0.id == w.id }) {
                    menuWindow = w   // held in place: the window's actions
                }
            },
            onHoldCancel: {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { held = nil }
                if model.drag != nil { model.cancelDrag() }
            },
            swipeEnabled: swipeEnabled,
            onSwipe: { dx in
                cardGestureClock.mark()
                if let r = revealed, r != w.id { revealed = nil }
                let base: CGFloat = revealed == w.id ? -Self.revealWidth : 0
                var x = base + dx
                if x > 0 { x *= 0.25 }
                if x < -Self.revealWidth { x = -Self.revealWidth + (x + Self.revealWidth) * 0.3 }
                swipe = (w.id, x)
            },
            onSwipeEnd: { _, velocity in
                cardGestureClock.mark()
                let x = swipe?.id == w.id ? swipe!.dx : 0
                let open = velocity < -400 || (x < -Self.revealWidth / 2 && velocity < 300)
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    revealed = open ? w.id : (revealed == w.id ? nil : revealed)
                    swipe = nil
                }
                if open { UISelectionFeedbackGenerator().selectionChanged() }
            },
            globalOrigin: origin)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            .shadow(color: .black.opacity(0.5), radius: 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func emptyText(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity).padding(.vertical, 24)
    }

    private func appChip(_ app: MacAppItem) -> some View {
        Button { onApp(app) } label: {
            VStack(spacing: 4) {
                MacAppIcon(model: model, bundleID: app.bundleID, name: app.name, size: 48)
                Text(app.name).font(.caption2).foregroundStyle(.white).lineLimit(1).frame(width: 72)
                Text(app.running ? (app.windowCount > 0 ? String(localized: "\(app.windowCount) open") : String(localized: "Running"))
                                 : String(localized: "Not running"))
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
            }
        }
        .buttonStyle(.plain)
        .overlay(GeometryReader { g in
            StagePeekCardGestures.app(app, model: model, heldAt: $heldAt, clock: cardGestureClock, origin: g.frame(in: .global).origin,
                                      onTap: { onApp(app) }, onDragEnded: onDragEnded)
        })
        .onAppear { model.requestIcons([app.bundleID]) }
        .accessibilityLabel(app.name)
    }

    private func appHeader(_ app: MacAppItem, count: Int) -> some View {
        HStack(spacing: 12) {
            MacAppIcon(model: model, bundleID: app.bundleID, name: app.name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).foregroundStyle(.white)
                Text(count > 0 ? (count == 1 ? String(localized: "1 window") : String(localized: "\(count) windows"))
                     : (app.running ? String(localized: "Running, no open windows") : String(localized: "Not running")))
                    .font(.caption).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            // Its windows show below; with none, its empty state offers it (beside Open on Mac).
            if count > 0, let onFullscreen, model.canOpenFullscreen(app) {
                Button { onFullscreen(app) } label: {
                    Label("Open Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .buttonStyle(.plain).foregroundStyle(.white)
                .legibleGlass(Capsule())
                .accessibilityLabel(String(localized: "Open \(app.name) fullscreen on this device"))
                .accessibilityIdentifier("stagePeekAppOpenFullscreen")
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 3)
    }

    private func emptyApp(_ app: MacAppItem) -> some View {
        VStack(spacing: 12) {
            MacAppIcon(model: model, bundleID: app.bundleID, name: app.name, size: 72)
            Text(app.running ? String(localized: "\(app.name) has no windows you can show.") : String(localized: "\(app.name) isn't open on the Mac."))
                .font(.callout).foregroundStyle(.white).multilineTextAlignment(.center)
            if model.launching.contains(app.bundleID) {
                ProgressView(String(localized: "Opening on the Mac…")).tint(.white).foregroundStyle(.white)
            } else {
                Button { model.launch(app.bundleID) } label: {
                    Label("Open on Mac", systemImage: "arrow.up.forward.app").font(.body.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                }
                .buttonStyle(.plain).foregroundStyle(.white)
                .legibleGlass(Capsule())
                .disabled(!inputAllowed)
                .opacity(inputAllowed ? 1 : 0.5)
                .accessibilityIdentifier("stagePeekOpenOnMac")
                // Opens it the same way, then shows its window alone, fullscreen here (control only,
                // as Open on Mac: without it the Request Control row below is the way).
                if let onFullscreen, inputAllowed, model.canOpenFullscreen(app) {
                    Button { onFullscreen(app) } label: {
                        Label("Open Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right").font(.body.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .legibleGlass(Capsule())
                    .accessibilityLabel(String(localized: "Open \(app.name) on the Mac, fullscreen on this device"))
                    .accessibilityIdentifier("stagePeekOpenFullscreen")
                }
                if !inputAllowed {
                    Text("Opening apps needs control of the Mac.")
                        .font(.caption).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                    RequestControlInline(compact: true)
                }
                if model.launchFailed == app.bundleID {
                    Text("The Mac couldn't open \(app.name).").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

/// When a card last swiped or was held, so the gallery's own flick ignores that touch.
final class CardGestureClock {
    private var last: TimeInterval = 0
    func mark() { last = CACurrentMediaTime() }
    var recent: Bool { CACurrentMediaTime() - last < 0.8 }
}

// MARK: - Launchpad

/// Every Mac app as a searchable grid: Favorites, Recents, Running, All.
/// Picking an app shows its windows (or its empty state); nothing launches by itself.
struct StagePeekLaunchpad: View {
    @ObservedObject var model: WorkspaceModel
    let inputAllowed: Bool
    let onPick: (MacAppItem) -> Void
    let onClose: () -> Void
    /// Open Fullscreen: the app's window alone, fullscreen on this device (nil: not offered).
    var onFullscreen: ((MacAppItem) -> Void)? = nil
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @AppStorage("stagePeek.favorites") private var favoritesRaw = ""
    @Environment(\.controlRequest) private var controlRequest

    private var favorites: [String] { favoritesRaw.split(separator: "\n").map(String.init) }

    private func toggleFavorite(_ bundle: String) {
        var f = favorites
        if let i = f.firstIndex(of: bundle) { f.remove(at: i) } else { f.append(bundle) }
        favoritesRaw = f.joined(separator: "\n")
    }

    var body: some View {
        let apps = model.apps
        let filtered = query.isEmpty ? apps : WorkspaceSearch.search(query, apps: apps, windows: []).apps
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                StagePeekSearchPill(query: $query, focused: $searchFocused, placeholder: String(localized: "Search all apps"))
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 42, height: 42).legibleGlass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close All Apps")
                .accessibilityIdentifier("stagePeekAllAppsClose")
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)   // off the screen's edges (owner's screenshot, 2026-11-15)
            if !inputAllowed {
                // Open on Mac (in each app's menu) needs control and is hidden without it.
                MoreActionsNeedControl(detail: String(localized: "Request Control for more actions, like opening apps on the Mac."))
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 16)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if apps.isEmpty {
                        ProgressView(String(localized: "Loading apps…")).tint(.white).foregroundStyle(.white).frame(maxWidth: .infinity).padding(40)
                    } else if query.isEmpty {
                        let favs = favorites.compactMap { b in apps.first { $0.bundleID == b } }
                        if !favs.isEmpty { section(String(localized: "Favorites"), favs) }
                        let recents = WorkspaceSearch.recents(apps)
                        if !recents.isEmpty { section(String(localized: "Recent"), recents) }
                        let running = apps.filter(\.running)
                        if !running.isEmpty { section(String(localized: "Running"), running) }
                        section(String(localized: "All Apps"), apps)
                    } else if filtered.isEmpty {
                        Text("No apps match “\(query)”.").foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity).padding(30)
                    } else {
                        section(String(localized: "Results"), filtered)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.top, 12)
    }

    private func section(_ title: String, _ list: [MacAppItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 14) {
                ForEach(list) { app in
                    Button { onPick(app) } label: {
                        VStack(spacing: 4) {
                            MacAppIcon(model: model, bundleID: app.bundleID, name: app.name, size: 54)
                                .overlay(alignment: .topTrailing) {
                                    if favorites.contains(app.bundleID) {
                                        Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(.yellow).offset(x: 4, y: -4)
                                    }
                                }
                            Text(app.name).font(.caption2).foregroundStyle(.white).lineLimit(1)
                            Circle().fill(Color.white.opacity(app.running ? 0.85 : 0)).frame(width: 4, height: 4)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .onAppear { model.requestIcons([app.bundleID]) }
                    .contextMenu {
                        Button { toggleFavorite(app.bundleID) } label: {
                            favorites.contains(app.bundleID) ? Label("Remove from Favorites", systemImage: "star.slash")
                                : Label("Add to Favorites", systemImage: "star")
                        }
                        Button { onPick(app) } label: { Label("Show Windows", systemImage: "macwindow.on.rectangle") }
                        if let onFullscreen, model.canOpenFullscreen(app) {
                            // A window it has needs no control; opening it does (hidden without).
                            Button { onFullscreen(app) } label: {
                                Label("Open Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                            }
                            .accessibilityLabel(String(localized: "Open \(app.name) fullscreen on this device"))
                            .accessibilityIdentifier("stagePeekAllAppsOpenFullscreen")
                        }
                        if inputAllowed {
                            Button { model.launch(app.bundleID) } label: { Label("Open on Mac", systemImage: "arrow.up.forward.app") }
                        } else if let controlRequest, controlRequest.state != .requestsDisabled {
                            // Never opens after a grant by itself; the person chooses Open on Mac again.
                            Button { controlRequest.request() } label: {
                                Label(String(localized: "Request Control to Open on Mac"), systemImage: "hand.raised")
                            }
                        }
                    }
                    .accessibilityLabel(app.name)
                    .accessibilityValue((app.running ? String(localized: "Running") : String(localized: "Not running"))
                                        + (favorites.contains(app.bundleID) ? ", " + String(localized: "Favorite") : ""))
                    .accessibilityIdentifier("stagePeekAllAppsItem")
                }
            }
        }
    }
}
