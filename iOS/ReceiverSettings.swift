import SwiftUI
import UIKit

// MARK: - Adaptive Settings

/// Receiver Settings: one category model (`MobileSettingsCategory`) and one
/// set of pages for both size classes. Regular width (iPad) shows a native
/// sidebar with the selected page beside it; compact width (iPhone)
/// collapses the same split view into a category list with pushed pages.
///
/// The root deliberately observes nothing: each page observes only what it
/// shows, so stream telemetry never rebuilds pages (or text fields) that
/// don't display it.
struct SettingsView: View {
    let receiver: StreamReceiver
    let controlStore: ReceiverControlStore
    let pictureInPicture: ReceiverPictureInPictureController
    let haptics: ReceiverHaptics
    /// Demo Mode: sample session state. Pages that need a real Mac show
    /// demo pages instead (see `DemoSettingsPresentation`).
    var demo: DemoSession?
    /// Unified Clipboard with the connected Mac.
    var clipboard: ClipboardModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var selection: MobileSettingsCategory?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var query = ""
    /// The setting a search result pointed at; its page scrolls to it and
    /// tints it briefly.
    @State private var highlight: String?

    /// An unfolded iPhone uses the same category list as its cover screen.
    /// Ordinary wide landscape keeps the standard split-view behavior.
    private var navigationWidth: UserInterfaceSizeClass? {
        if !controlStore.supportsPadControls, verticalSizeClass == .regular { return .compact }
        return horizontalSizeClass
    }

    private static var debugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $selection) {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ForEach(MobileSettingsCategory.Group.allCases, id: \.self) { group in
                        Section {
                            ForEach(MobileSettingsCategory.visibleInThisBuild.filter { $0.group == group }) { category in
                                NavigationLink(value: category) {
                                    Label(category.title, systemImage: category.systemImage)
                                }
                            }
                        }
                    }
                } else {
                    searchResults
                }
            }
            .modifier(DemoSettingsBannerInset(active: demo != nil))
            .navigationTitle("Settings")
            .searchable(text: $query, placement: .sidebar, prompt: Text("Search Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .modifier(HidesSidebarToggle())
        } detail: {
            NavigationStack {
                if let selection {
                    page(for: selection)
                        .environment(\.settingsHighlight, highlight)
                        .modifier(DemoSettingsBannerInset(active: demo != nil))
                } else {
                    Text("Select a category")
                        .foregroundStyle(.secondary)
                }
            }
            // A new category starts at its own root, never inside the
            // previous category's pushed pages.
            .id(selection)
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.horizontalSizeClass, navigationWidth)
        // Settings owns its system chrome: the receiver surface behind it
        // hides the status bar and home indicator, and a presentation that
        // inherited that would lay its navigation bar out under the top
        // system region. With the status bar shown here, the split view's
        // own safe area keeps every header and toolbar below it — through
        // rotation and re-presentation alike.
        .statusBarHidden(false)
        .persistentSystemOverlays(.automatic)
        .onAppear {
            if selection == nil {
                selection = MobileSettingsCategory.initialSelection(regularWidth: navigationWidth == .regular)
            }
        }
        .task(id: highlight) {
            guard highlight != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            withAnimation(.easeOut(duration: 0.4)) { highlight = nil }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = MobileSettingsSearchIndex.search(query, isPad: controlStore.isPad, debug: Self.debugBuild)
        if results.isEmpty {
            Text("No Results").foregroundStyle(.secondary)
        } else {
            ForEach(results) { item in
                Button {
                    highlight = item.isCategory ? nil : item.id
                    selection = item.category
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(.primary)
                            if !item.isCategory {
                                Text(item.category.title).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: item.category.systemImage)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func page(for category: MobileSettingsCategory) -> some View {
        if let demo, DemoSettingsPresentation.presentation(for: category) == .demo {
            DemoSettingsPage(category: category, demo: demo, controlStore: controlStore)
        } else {
            realPage(for: category)
        }
    }

    @ViewBuilder
    private func realPage(for category: MobileSettingsCategory) -> some View {
        switch category {
        case .general:
            GeneralSettingsPage(receiver: receiver, controlStore: controlStore)
        case .display:
            DisplaySettingsPage(receiver: receiver, controlStore: controlStore, pictureInPicture: pictureInPicture)
        case .input:
            InputSettingsPage(controlStore: controlStore, isDemo: demo != nil) { [demo] allowed in
                if let demo { demo.setInputAllowed(allowed) } else { receiver.requestAllowInput(allowed) }
            }
        case .gestures:
            GestureSettingsPage(controlStore: controlStore)
        case .controls:
            ControlSettingsPage(controlStore: controlStore, haptics: haptics)
        case .audio:
            AudioSettingsPage(receiver: receiver, controlStore: controlStore)
        case .connections:
            ConnectionSettingsPage(receiver: receiver)
        case .pairedMacs:
            PairedMacsSettingsPage(receiver: receiver)
        case .remoteAccess:
            RemoteAccessSettingsPage(receiver: receiver)
        case .clipboard:
            if let clipboard {
                ClipboardSettingsPage(clipboard: clipboard)
            } else {
                SettingsForm { Text("Unified Clipboard works with a connected Mac, not in Demo Mode.").foregroundStyle(.secondary) }
                    .navigationTitle("Clipboard")
            }
        case .permissions:
            PermissionsSettingsPage()
        case .diagnostics:
            DiagnosticsSettingsPage(receiver: receiver)
        case .about:
            AboutSettingsPage(defaults: DemoSession.preferenceDefaults(demoActive: demo != nil))
        case .developer:
            #if DEBUG
            DeveloperSettingsPage(receiver: receiver)
            #else
            EmptyView()
            #endif
        }
    }
}

/// Binds one receiver preference through `ReceiverControlStore.update`.
@MainActor
func preferenceBinding<Value>(_ store: ReceiverControlStore,
                                      _ keyPath: WritableKeyPath<ReceiverControlPreferences, Value>) -> Binding<Value> {
    Binding(get: { store.preferences[keyPath: keyPath] },
            set: { value in store.update { $0[keyPath: keyPath] = value } })
}

/// The setting a search result points at — see `SettingsForm`.
private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

/// A settings page: a `Form` that scrolls to, and briefly tints, the row a
/// search result pointed at (rows opt in with `settingsAnchor`).
struct SettingsForm<Content: View>: View {
    @Environment(\.settingsHighlight) private var highlight
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            Form { content }
                .task(id: highlight) {
                    guard let highlight else { return }
                    // Let the pushed page finish laying out first.
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    withAnimation { proxy.scrollTo(highlight, anchor: .center) }
                }
        }
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: String
    @Environment(\.settingsHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .id(id)
            .listRowBackground(highlight == id ? Color.accentColor.opacity(0.18) : nil)
    }
}

extension View {
    /// Marks a row as the target of the search item with this id.
    func settingsAnchor(_ id: String) -> some View { modifier(SettingsAnchor(id: id)) }
}

extension View {
    /// A segmented picker, until the text is large enough that its segments would clip or
    /// truncate (the accessibility sizes): then a menu, whose row shows the whole title and value.
    func adaptivePickerStyle() -> some View { modifier(AdaptivePickerStyle()) }
}

private struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.pickerStyle(.menu)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

/// Settings' sidebar is its navigation, so it never collapses away.
private struct HidesSidebarToggle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.toolbar(removing: .sidebarToggle)
        } else {
            content
        }
    }
}

/// A setting's secondary explanation line.
struct SettingNote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
    }
}

// MARK: - General

private struct GeneralSettingsPage: View {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @AppStorage("journey.controlsIntroduced") private var controlsIntroduced = false
    @State private var showGuide = false
    @AppStorage(ReceiverAppearance.key) private var appearance = ReceiverAppearance.classic
    let receiver: StreamReceiver
    @ObservedObject var controlStore: ReceiverControlStore
    @AppStorage(ScreenAwakePolicy.preferenceKey) private var keepScreenAwake = ScreenAwakePolicy.defaultEnabled

    var body: some View {
        SettingsForm {
            Section {
                // Isolated from the receiver: a TextField that rebuilds
                // mid-tap loses focus (the "tap twice to edit" bug). This
                // subview owns its focus and doesn't observe the receiver.
                DeviceNameField { receiver.setServiceName($0) }
                    .settingsAnchor("deviceName")
            } header: {
                Text("Name")
            } footer: {
                Text("Shown in the Mac app's Wi-Fi connection menu. iOS hides this \(deviceKind)'s real name from apps, so set it here once.")
            }
            Section {
                Picker("Interface", selection: $design) {
                    Text("Classic").tag(DesignExperience.classic.rawValue)
                    Text("New (Preview)").tag(DesignExperience.unified.rawValue)
                }
                if design == DesignExperience.unified.rawValue {
                    Button("Essential Controls") {
                        controlsIntroduced = true
                        showGuide = true
                    }
                    .sheet(isPresented: $showGuide) {
                        JourneyControlGuide(natural: controlStore.preferences.touchStyle == .natural,
                                            done: { showGuide = false })
                    }
                }
            }
            if #available(iOS 26, *) {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        Text("Classic").tag(ReceiverAppearance.classic)
                        Text("Liquid Glass").tag(ReceiverAppearance.liquidGlass)
                    }
                } footer: {
                    Text("Liquid Glass uses the system's glass controls on Home and during a session. With Reduce Transparency or Increase Contrast on, controls stay solid.")
                }
            }
            Section {
                AutoReconnectToggle(receiver: receiver)
                    .settingsAnchor("autoReconnect")
            } header: {
                Text("Connection")
            } footer: {
                Text("Automatically reconnect to paired devices after connection interruptions. Turning this off only stops automatic reconnecting — Connect, Reconnect, and Wake & Connect still work, and an active session stays connected.")
            }
            Section {
                Toggle("Haptics", isOn: preferenceBinding(controlStore, \.hapticsEnabled))
                    .settingsAnchor("haptics")
            }
            Section {
                Toggle("Keep Screen Awake While Streaming", isOn: $keepScreenAwake)
                    .settingsAnchor("keepScreenAwake")
            } footer: {
                Text("While you watch a Mac's screen, this \(deviceKind) doesn't lock by itself. On Home, in Settings, in the background, or when a lost connection hasn't come back within 30 seconds, Auto-Lock works as usual.")
            }
        }
        .navigationTitle(MobileSettingsCategory.general.title)
    }
}

/// Its own view so only this toggle observes the receiver.
private struct AutoReconnectToggle: View {
    @ObservedObject var receiver: StreamReceiver
    var body: some View {
        Toggle("Auto-Reconnect", isOn: $receiver.autoReconnectEnabled)
    }
}

/// The device-name editor, deliberately kept out of any high-frequency
/// @ObservedObject so streaming updates can't rebuild it and steal focus.
struct DeviceNameField: View {
    @AppStorage("deviceName") private var deviceName = UIDevice.current.name
    @FocusState private var focused: Bool
    let onChange: (String) -> Void

    var body: some View {
        TextField("Device name", text: $deviceName)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .focused($focused)
            .onChange(of: deviceName) { name in onChange(name) }
    }
}

// MARK: - Display

private struct DisplaySettingsPage: View {
    @ObservedObject var receiver: StreamReceiver
    @ObservedObject var controlStore: ReceiverControlStore
    @ObservedObject var pictureInPicture: ReceiverPictureInPictureController
    @Environment(\.dismiss) private var dismiss
    @AppStorage(UseLessDataSettings.preferenceKey) private var useLessData = NetworkCost.DataPreference.auto.rawValue
    @AppStorage(UseLessDataSettings.answerKey) private var useLessDataAnswer = NetworkCost.MeteredAnswer.unanswered.rawValue

    var body: some View {
        SettingsForm {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Video", isOn: Binding(
                        get: { receiver.videoEnabled },
                        set: { receiver.requestVideoEnabled($0, preserveCaptureMode: true) }))
                        .disabled(!receiver.connected || !receiver.macSupportsVideoControl)
                    SettingNote("Turning video off makes the receiver a trackpad. Turn Video on to return to your display or window layout.")
                }
                .settingsAnchor("video")
                if receiver.videoEnabled { displayModeRows }
                Toggle("Show Surface Grid", isOn: preferenceBinding(controlStore, \.showSurfaceGrid))
                    .settingsAnchor("trackpadDots")
                Toggle("Trackpad Border", isOn: preferenceBinding(controlStore, \.showTrackpadBorder))
                Toggle("Touch Trail", isOn: preferenceBinding(controlStore, \.trackpadTouchTrail))
                    .settingsAnchor("trackpadTouchTrail")
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show Display Layout on Trackpad", isOn: preferenceBinding(controlStore, \.trackpadDisplayLayoutOptIn))
                    SettingNote("Shows the Mac pointer and display outlines with video off. Surface dots stay outside the outlines.")
                }
                .settingsAnchor("trackpadDisplayLayout")
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show Off-Screen Cursor Indicator", isOn: preferenceBinding(controlStore, \.showCursorLocator))
                    SettingNote("When the Mac pointer is somewhere you can't see, such as another display, an arrow at the edge points to it.")
                }
                .settingsAnchor("cursorLocator")
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Keep Pointer on Receiver Display", isOn: preferenceBinding(controlStore, \.keepPointerOnReceiverDisplay))
                    SettingNote("Applies to Trackpad while showing a single display. With video off, Trackpad can move across the Mac desktop.")
                }
                .settingsAnchor("keepPointerOnReceiverDisplay")
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Picture in Picture", isOn: preferenceBinding(controlStore, \.pictureInPictureEnabled))
                    SettingNote("Leaving MeowDisplay during a session keeps your Mac visible in a floating window. It shows your Mac; control stays in MeowDisplay.")
                    if let note = pictureInPictureNote {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .settingsAnchor("pictureInPicture")
                if pictureInPicture.isShowingWindow {
                    Button("Stop Picture in Picture") { pictureInPicture.stop() }
                } else if pictureInPicture.availability == .available {
                    Button {
                        // Started from the tap itself: AVKit only honors a
                        // manual start made in response to user action.
                        pictureInPicture.start()
                        dismiss()
                    } label: {
                        Label("Start Picture in Picture", systemImage: "pip.enter")
                    }
                }
            }
            streamingProfileSection
            maxFPSSection
            useLessDataSection
        }
        .navigationTitle(MobileSettingsCategory.display.title)
    }

    @ViewBuilder
    private var displayModeRows: some View {
        if receiver.macOffersWindows {
            Button(receiver.windowModeActive ? "Choose Windows…" : "Show Mac Windows…") {
                NotificationCenter.default.post(name: .meowOpenWindowOverview, object: nil)
            }
            Text("Shows Mac windows you pick, side by side, instead of a whole display. Only this device changes. Tip: hold three fingers still on the picture.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let confirmedMode = receiver.confirmedDisplayMode {
            Picker("Display Mode", selection: Binding(
                get: { receiver.pendingDisplayMode ?? confirmedMode },
                set: { receiver.requestDisplayMode($0) })) {
                ForEach(ReceiverDisplayMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                        .disabled(!receiver.videoEnabled && mode == .extend)
                }
            }
            .disabled(!receiver.connected
                      || receiver.macProtocolVersion < WireProtocol.displayModeWireVersion
                      || receiver.pendingDisplayMode != nil)
            .settingsAnchor("displayMode")
            if let pendingMode = receiver.pendingDisplayMode {
                LabeledContent("Switching to \(pendingMode.title)") {
                    ProgressView()
                }
            }
            if confirmedMode == .mirror,
               receiver.macProtocolVersion >= WireProtocol.mirrorDisplayWireVersion {
                mirrorDisplaySourcePicker
            }
            if confirmedMode == .extend,
               receiver.macProtocolVersion >= WireProtocol.extendShapeWireVersion {
                extendShapePicker
            }
        } else {
            LabeledContent("Display Mode",
                           value: receiver.connected ? String(localized: "Waiting for Mac") : String(localized: "Unavailable"))
        }
    }

    /// Remote control for the Mac's own canonical Mirror capture source
    /// (`SenderController.mirrorDisplayUUID`) — never an independent
    /// iOS-only preference. `nil` selection means Auto, mirroring the Mac's
    /// own nil-means-automatic semantic exactly (see
    /// `Mac/MirrorDisplaySelection.swift`).
    @ViewBuilder
    private var mirrorDisplaySourcePicker: some View {
        let state = receiver.mirrorDisplayState
        Picker("Mirror Display", selection: Binding(
            get: { state?.selectedUUID == nil ? "auto" : "manual" },
            set: { newValue in
                if newValue == "auto" {
                    receiver.requestMirrorDisplaySelection(nil)
                } else if let uuid = state?.selectedUUID ?? state?.displays.first?.uuid {
                    receiver.requestMirrorDisplaySelection(uuid)
                }
            })) {
            Text("Auto").tag("auto")
            Text("Manual").tag("manual")
        }
        .disabled(!receiver.connected || state == nil)
        if let state, state.selectedUUID != nil {
            if state.displays.isEmpty {
                SettingNote("No displays reported.")
            } else {
                ForEach(state.displays, id: \.uuid) { display in
                    Button {
                        receiver.requestMirrorDisplaySelection(display.uuid)
                    } label: {
                        HStack {
                            Text(display.isMain ? String(localized: "\(display.name) (Main)", comment: "A display name, marked as the Mac's main display.") : display.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if state.selectedUUID == display.uuid {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityAddTraits(state.selectedUUID == display.uuid ? .isSelected : [])
                }
                if let selected = state.selectedUUID, !state.displays.contains(where: { $0.uuid == selected }) {
                    Text("Selected display unavailable")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    /// Requests an Extend virtual-display shape change (PROTOCOL.md 6.7).
    /// The Mac remains authoritative — this only requests; the shown value
    /// always tracks `confirmedExtendShape`/`pendingExtendShape`.
    @ViewBuilder
    private var extendShapePicker: some View {
        if let confirmed = receiver.confirmedExtendShape {
            let current = receiver.pendingExtendShape ?? confirmed
            Picker("Extend Shape", selection: Binding(
                get: { current.shape },
                set: { shape in
                    var preference = current
                    preference.shape = shape
                    receiver.requestExtendShape(preference)
                })) {
                ForEach(ExtendDisplayShape.allCases) { shape in
                    Text(shape.title).tag(shape)
                }
            }
            .disabled(!receiver.connected || receiver.pendingExtendShape != nil)
            if current.shape == .automatic {
                Toggle("Use Full Display", isOn: Binding(
                    get: { current.useFullDisplay },
                    set: { value in
                        var preference = current
                        preference.useFullDisplay = value
                        receiver.requestExtendShape(preference)
                    }))
                .disabled(!receiver.connected || receiver.pendingExtendShape != nil)
            }
            // Shown only for a Mac that reported `desktopSize` in its last
            // `extendShapeState` (an older Mac would ignore the request).
            if receiver.macReportsDesktopSize {
                Picker("Display Scaling", selection: Binding(
                    get: { current.desktopSize },
                    set: { size in
                        var preference = current
                        preference.desktopSize = size
                        receiver.requestExtendShape(preference)
                    })) {
                    ForEach(ExtendDesktopSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .disabled(!receiver.connected || receiver.pendingExtendShape != nil)
                Text(String(localized: "Makes text and controls larger on the extended desktop on this device. macOS System Settings can't change this display's resolution; MeowDisplay manages it."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if receiver.pendingExtendShape != nil {
                LabeledContent("Updating Extend shape…") { ProgressView() }
            }
            if let text = fpsLimitationText {
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            LabeledContent("Extend Shape", value: receiver.connected ? String(localized: "Waiting for Mac") : String(localized: "Unavailable"))
        }
    }

    /// Re-sent by the Mac on every capture (re)start, derived entirely from
    /// `receiver.lastMaxFPSState` — never guessed from the shape alone.
    private var fpsLimitationText: String? {
        guard let state = receiver.lastMaxFPSState else { return nil }
        if state.encoderSafeFPS >= state.requestedFPS {
            return nil
        }
        return String(localized: "\(receiver.streamingProfile.label) requests \(state.requestedFPS) FPS. Limited to \(state.encoderSafeFPS) FPS at this display size.",
                      comment: "The first value is a streaming profile name, such as Performance.")
    }

    @ViewBuilder
    private var streamingProfileSection: some View {
        // In Automatic the Mac applies a fixed profile and priority, so these
        // pickers couldn't change anything (issue #142).
        let macAutomatic = receiver.macStreamingMode == .automatic
        Section {
            let profileBinding = Binding<StreamingProfile>(
                get: { receiver.streamingProfile },
                set: { receiver.requestStreamingProfile($0, customFrameRate: receiver.customFrameRate) })
            Picker("Streaming Profile", selection: profileBinding) {
                ForEach(StreamingProfile.allCases) { profile in
                    Text(profile.label).tag(profile)
                }
            }
            .disabled(macAutomatic)
            .settingsAnchor("streamingProfile")
            Text(receiver.streamingProfile.explanation).font(.footnote).foregroundStyle(.secondary)
            if receiver.streamingProfile == .custom {
                let frameRateBinding = Binding<CustomFrameRateSelection>(
                    get: { receiver.customFrameRate },
                    set: { receiver.requestStreamingProfile(.custom, customFrameRate: $0) })
                Picker("Frame Rate", selection: frameRateBinding) {
                    ForEach(CustomFrameRateSelection.allCases) { frameRate in
                        Text(frameRate.label).tag(frameRate)
                    }
                }
                .disabled(macAutomatic)
            }
            let priorityBinding = Binding<StreamingPriority>(
                get: { receiver.streamingPriority },
                set: { receiver.requestStreamingPriority($0) })
            VStack(alignment: .leading, spacing: 8) {
                Text("Streaming Priority")
                    .accessibilityHidden(true)   // the picker carries the same label
                Picker("Streaming Priority", selection: priorityBinding) {
                    ForEach(StreamingPriority.pickerOrder) { priority in
                        Text(priority.label).tag(priority)
                    }
                }
                .adaptivePickerStyle()
                .labelsHidden()
            }
            .disabled(macAutomatic)
            .settingsAnchor("streamingPriority")
            Text(receiver.streamingPriority.explanation).font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("Streaming")
        } footer: {
            if let note = ReceiverStreamingModeNote.text(for: receiver.macStreamingMode) {
                Text(note)
            }
        }
    }

    /// Receiver-enforced max-FPS control, request/confirm-aware — disabled
    /// while a request is in flight, and only offering tiers the Mac says are
    /// reachable right now.
    @ViewBuilder
    private var maxFPSSection: some View {
        if receiver.macProtocolVersion >= WireProtocol.maxFPSWireVersion {
            Section {
                if let confirmed = receiver.confirmedMaxFPS {
                    let current = receiver.pendingMaxFPS ?? confirmed
                    Toggle("Enforce Maximum FPS", isOn: Binding(
                        get: { current.enabled },
                        set: { enabled in
                            var preference = current
                            preference.enabled = enabled
                            receiver.requestMaxFPS(preference)
                        }))
                        .disabled(!receiver.connected || receiver.pendingMaxFPS != nil)
                        .settingsAnchor("maxFPS")
                    if current.enabled {
                        let tiers = MaxFPSPicker.tiers(reported: receiver.lastMaxFPSState?.availableTiers)
                        Picker("Maximum FPS", selection: Binding(
                            get: { MaxFPSPicker.selection(current, among: tiers) },
                            set: { fps in
                                var preference = current
                                preference.maxFPS = fps
                                receiver.requestMaxFPS(preference)
                            })) {
                            ForEach(tiers, id: \.self) { fps in
                                Text("\(fps)").tag(fps)
                            }
                        }
                        .disabled(!receiver.connected || receiver.pendingMaxFPS != nil)
                    }
                    if receiver.pendingMaxFPS != nil {
                        LabeledContent("Updating Maximum FPS…") { ProgressView() }
                    }
                } else {
                    LabeledContent("Maximum FPS", value: receiver.connected ? String(localized: "Waiting for Mac") : String(localized: "Unavailable"))
                }
            } footer: {
                Text("Caps how fast this Mac streams to this device, on top of its normal profile/display limits.")
            }
        }
    }

    /// "Use less data" (#123): Automatic / On / Off, and in Automatic the
    /// remembered answer for mobile data, which stays reversible here. Sent
    /// to the Mac in hello; it never stops a stream, only lowers quality on
    /// this device's stream while the Mac's Streaming Mode is Automatic.
    @ViewBuilder
    private var useLessDataSection: some View {
        let preference = NetworkCost.DataPreference(rawValue: useLessData) ?? .auto
        Section {
            Picker("Use Less Data", selection: Binding(
                get: { preference },
                set: { useLessData = $0.rawValue; ReceiverAdaptiveState.shared.setSettings(UseLessDataSettings.load()) })) {
                Text("Automatic").tag(NetworkCost.DataPreference.auto)
                Text("On").tag(NetworkCost.DataPreference.on)
                Text("Off").tag(NetworkCost.DataPreference.off)
            }
            .settingsAnchor("useLessData")
            if preference == .auto {
                Picker("On Mobile Data", selection: Binding(
                    get: { NetworkCost.MeteredAnswer(rawValue: useLessDataAnswer) ?? .unanswered },
                    set: { useLessDataAnswer = $0.rawValue; ReceiverAdaptiveState.shared.setSettings(UseLessDataSettings.load()) })) {
                    Text("Ask").tag(NetworkCost.MeteredAnswer.unanswered)
                    Text("Save Data").tag(NetworkCost.MeteredAnswer.saveData)
                    Text("Full Quality").tag(NetworkCost.MeteredAnswer.keepQuality)
                }
            }
        } footer: {
            Text("Automatic saves data in Low Data Mode (on this device or the Mac), and on mobile data if you choose Save Data. Full Quality on mobile data still saves in Low Data Mode. Off always streams at full quality, even in Low Data Mode. Saving data lowers resolution, bitrate and frame rate for this device only. The stream never stops. Applies while the Mac's Streaming Mode is Automatic.")
        }
    }

    /// Why Picture in Picture can't run even though it's turned on, when
    /// that reason is something other than simply waiting for live video.
    private var pictureInPictureNote: String? {
        switch pictureInPicture.availability {
        case .unsupported:
            return String(localized: "Picture in Picture isn't supported on this device.")
        case .requiresSystemVideoLayer:
            return String(localized: "Unavailable while the experimental Metal renderer is on.")
        case .available, .turnedOff, .waitingForVideo:
            return nil
        }
    }
}

// MARK: - Input

private struct InputSettingsPage: View {
    @Environment(\.lockMacClient) private var lockMacClient
    @ObservedObject var controlStore: ReceiverControlStore
    /// Demo Mode: Allow Input is a local sample state, never a Mac request.
    let isDemo: Bool
    let requestInput: (Bool) -> Void
    /// Demo Mode keeps this in the demo domain, never the real preference.
    @AppStorage private var zoomWhileTyping: Bool

    init(controlStore: ReceiverControlStore, isDemo: Bool, requestInput: @escaping (Bool) -> Void) {
        self.controlStore = controlStore
        self.isDemo = isDemo
        self.requestInput = requestInput
        _zoomWhileTyping = AppStorage(wrappedValue: true, "zoomWhileTyping",
                                      store: DemoSession.preferenceDefaults(demoActive: isDemo))
    }

    var body: some View {
        SettingsForm {
            Section {
                // Never optimistic: this only ever reflects the Mac's last
                // CONFIRMED decision (`ReceiverControlStore.sessionInputState`).
                LabeledContent("Status", value: controlStore.sessionInputState.receiverDisplayText)
                    .settingsAnchor("control")
                switch controlStore.sessionInputState {
                case .off, .notAllowed:
                    Button(isDemo ? String(localized: "Request Control (Demo)") : String(localized: "Request Control")) {
                        controlStore.noteInputTurnedOffByUser(false)
                        requestInput(true)
                    }
                case .requesting:
                    EmptyView()
                case .allowed:
                    Button(isDemo ? String(localized: "Turn Off Control (Demo)") : String(localized: "Turn Off"), role: .destructive) {
                        controlStore.noteInputTurnedOffByUser(true)
                        requestInput(false)
                    }
                case .requestsDisabled:
                    SettingNote("This Mac isn't accepting control requests from this device right now. Enable it from the Mac's Input settings.")
                }
            } footer: {
                if isDemo {
                    Text("Demo: Request Control is simulated on this \(deviceKind). No Mac is asked and nothing is sent. Settings always stays reachable, even in View Only.")
                } else {
                    Text("Settings always stays reachable, even in View Only.")
                }
            }
            if let lockMacClient { LockMacSection(workspace: lockMacClient) }
            if let lockMacClient {
                StageManagerSection(workspace: lockMacClient, control: InlineControlRequest(state: controlStore.sessionInputState, request: {
                    controlStore.noteInputTurnedOffByUser(false)
                    requestInput(true)
                }))
            }
            Section {
                Picker("Input Mode", selection: preferenceBinding(controlStore, \.inputMode)) {
                    ForEach(PointerInputMode.allCases) { Text($0.title).tag($0) }
                }
                .adaptivePickerStyle()
                .settingsAnchor("inputMode")
                Text(controlStore.preferences.inputMode.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if controlStore.preferences.inputMode == .direct {
                    Picker("Touch Style", selection: preferenceBinding(controlStore, \.touchStyle)) {
                        ForEach(DirectTouchStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .adaptivePickerStyle()
                    .settingsAnchor("touchStyle")
                    .accessibilityIdentifier("touchStylePicker")
                    Text(controlStore.preferences.touchStyle == .natural
                         ? "Tap to click, swipe to scroll, press then move to drag, touch and hold to right-click. Pinch follows the Pinch setting in Gestures."
                         : "The finger is the pointer: tap to click, tap then hold to drag. Choose Natural Touch for macOS-style touch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if controlStore.preferences.touchStyle == .classic {
                        smartTouchRows
                    }
                }
            } header: {
                Text("Input Mode")
            }
            Section {
                HStack {
                    Text("Trackpad Sensitivity")
                    Spacer()
                    if controlStore.preferences.trackpadSensitivity != PointerGestureConfig.defaultTrackpadSensitivity {
                        Button("Reset") {
                            controlStore.update { $0.trackpadSensitivity = PointerGestureConfig.defaultTrackpadSensitivity }
                        }
                        .font(.footnote)
                    }
                }
                Slider(value: preferenceBinding(controlStore, \.trackpadSensitivity),
                       in: PointerGestureConfig.trackpadSensitivityRange, step: 0.1) {
                    Text("Trackpad Sensitivity")
                } minimumValueLabel: {
                    Text("Slow")
                } maximumValueLabel: {
                    Text("Fast")
                }
                .font(.footnote)
                .settingsAnchor("trackpadSensitivity")
            } footer: {
                Text("Sensitivity only affects Trackpad mode's one-finger pointer movement.")
            }
            Section {
                Toggle("Natural Vertical Scrolling", isOn: preferenceBinding(controlStore, \.invertVerticalScroll))
                    .settingsAnchor("scrollDirection")
                Toggle("Natural Horizontal Scrolling", isOn: preferenceBinding(controlStore, \.invertHorizontalScroll))
                Picker("Edge Scrolling", selection: preferenceBinding(controlStore, \.edgeScrolling)) {
                    ForEach(EdgeScrolling.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .settingsAnchor("rightScrollStrip")
                if controlStore.preferences.edgeScrolling == .manual {
                    Toggle("Vertical Scrollbar", isOn: preferenceBinding(controlStore, \.verticalEdgeScrolling))
                    if controlStore.preferences.verticalEdgeScrolling {
                        Picker("Vertical Position", selection: preferenceBinding(controlStore, \.verticalScrollEdge)) {
                            Text("Left").tag(VerticalScrollEdge.left)
                            Text("Right").tag(VerticalScrollEdge.right)
                        }
                    }
                    Toggle("Horizontal Scrollbar", isOn: preferenceBinding(controlStore, \.horizontalEdgeScrolling))
                    if controlStore.preferences.horizontalEdgeScrolling {
                        Picker("Horizontal Position", selection: preferenceBinding(controlStore, \.horizontalScrollEdge)) {
                            Text("Top").tag(HorizontalScrollEdge.top)
                            Text("Bottom").tag(HorizontalScrollEdge.bottom)
                        }
                    }
                }
                Slider(value: preferenceBinding(controlStore, \.edgeScrollSensitivity),
                       in: EdgeScrollSensitivity.range, step: 0.1) {
                    Text("Edge Scroll Sensitivity")
                } minimumValueLabel: {
                    Text("Slow")
                } maximumValueLabel: {
                    Text("Fast")
                }
                .settingsAnchor("edgeScrollSensitivity")
                Toggle("Scroll Momentum", isOn: preferenceBinding(controlStore, \.scrollMomentumEnabled))
                Toggle("Scroll Motion Feedback", isOn: preferenceBinding(controlStore, \.scrollMotionFeedback))
            } header: {
                Text("Scrolling")
            } footer: {
                Text("On, content moves with your fingers, like a Mac trackpad's natural scrolling. Turn an axis off to reverse just that direction; diagonal scrolls follow both. Moving your own view of the Mac isn't affected.")
            }
            Section {
                Toggle("Zoom While Typing", isOn: $zoomWhileTyping)
                    .settingsAnchor("zoomWhileTyping")
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Enlarge the area you're typing in when the keyboard is open.")
            }
        }
        .navigationTitle(MobileSettingsCategory.input.title)
    }

    @ViewBuilder
    private var smartTouchRows: some View {
        Toggle(isOn: preferenceBinding(controlStore, \.smartTouchEnabled)) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: "Smart Touch")
                    Text("Experimental")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.2)))
                        .foregroundStyle(.orange)
                }
                SettingNote("Scroll with one finger in any direction. Hold a title bar, then drag, to move its window. Elsewhere, touch and hold for normal Direct Touch. Falls back to Direct Touch when the Mac can't identify the area.")
            }
        }
        .settingsAnchor("smartTouch")
        if controlStore.preferences.smartTouchEnabled {
            Toggle(isOn: preferenceBinding(controlStore, \.smartTouchLongPressHapticEnabled)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Smart Touch Haptics", comment: "Toggle label. \"Smart Touch\" is the feature's brand name and must stay untranslated; only \"Haptics\" is translatable.")
                    Text(controlStore.preferences.hapticsEnabled
                         ? "Builds while you hold a title bar, then ticks when the window can move. Also confirms switching to Direct Touch."
                         : "Off while Haptics is turned off.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!controlStore.preferences.hapticsEnabled)
            .settingsAnchor("smartTouchHaptics")
        }
    }
}

// MARK: - Gestures

private struct GestureSettingsPage: View {
    @ObservedObject var controlStore: ReceiverControlStore

    var body: some View {
        SettingsForm {
            Section {
                targetPicker("Pinch / Zoom", \.pinchTarget)
                    .settingsAnchor("pinch")
                targetPicker("Rotation", \.rotateTarget)
                    .settingsAnchor("rotation")
                Toggle("Snap Rotation", isOn: preferenceBinding(controlStore, \.snapRotation))
                    .disabled(controlStore.preferences.rotateTarget != .viewport)
                if controlStore.preferences.pinchTarget == .app || controlStore.preferences.rotateTarget == .app {
                    NavigationLink("App Gesture Commands") {
                        AppGestureCommandsView(store: controlStore)
                    }
                }
            } header: {
                Text("Pinch and Rotation")
            } footer: {
                Text("Video Off temporarily routes pinch and rotate to App without changing these saved choices. App mode is experimental: instead of injecting native gestures into the foreground app, it sends the keyboard commands configured in App Gesture Commands.")
            }
            Section {
                Toggle("Prefer MeowDisplay Gestures", isOn: preferenceBinding(controlStore, \.preferMeowDisplayGestures))
                    .settingsAnchor("preferGestures")
            } footer: {
                Text("While you're controlling the Mac, MeowDisplay gets priority for the gestures it supports: the first swipe from a screen edge goes to the Mac, and three-finger swipes aren't taken by editing shortcuts. Some \(deviceKind) and accessibility gestures always stay with the system, and VoiceOver always takes precedence.")
            }
            Section {
                Toggle("Allow Local View Navigation", isOn: preferenceBinding(controlStore, \.allowLocalViewNavigation))
                    .settingsAnchor("localViewNavigation")
                if controlStore.preferences.allowLocalViewNavigation {
                    if controlStore.isPad {
                        LabeledContent("Move View", value: String(localized: "Drag to move, pinch to zoom"))
                            .settingsAnchor("moveView")
                    }
                    LabeledContent("Reset View", value: String(localized: "Double-tap with two fingers"))
                        .settingsAnchor("resetView")
                }
            } header: {
                Text("Viewport")
            } footer: {
                if controlStore.isPad {
                    Text("Pan, zoom and rotate your own view of the Mac — until an edge of your Mac reaches the middle of the screen. This never sends anything to the Mac, so it works even in View Only. Move View lets one finger move the picture without clicking or scrolling on the Mac; two-finger scrolling always goes to the Mac.")
                } else {
                    Text("Pan, zoom and rotate your own view of the Mac — until an edge of your Mac reaches the middle of the screen. This never sends anything to the Mac, so it works even in View Only. Two-finger scrolling always goes to the Mac.")
                }
            }
            AutoPanSettingsSection(controlStore: controlStore)
        }
        .navigationTitle(MobileSettingsCategory.gestures.title)
    }

    private func targetPicker(_ title: LocalizedStringKey,
                              _ keyPath: WritableKeyPath<ReceiverControlPreferences, ReceiverGestureTarget>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Picker(title, selection: preferenceBinding(controlStore, keyPath)) {
                ForEach(ReceiverGestureTarget.allCases) { Text($0.title).tag($0) }
            }
            .adaptivePickerStyle()
            .labelsHidden()
            if controlStore.preferences[keyPath: keyPath] == .app {
                SettingNote("Experimental app command mode")
            }
        }
    }
}

/// Auto-Pan: On, Off, or Custom with a switch for each view. Manual panning and zooming
/// never depend on it.
private struct AutoPanSettingsSection: View {
    @ObservedObject var controlStore: ReceiverControlStore

    private var preference: AutoPanPreference { controlStore.preferences.autoPan }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Auto-Pan")
                Picker("Auto-Pan", selection: Binding(
                    get: { preference.mode },
                    set: { mode in controlStore.update { $0.autoPan.mode = mode } })) {
                    Text("On", comment: "Auto-Pan: every view").tag(AutoPanPreference.Mode.on)
                    Text("Off", comment: "Auto-Pan: no view").tag(AutoPanPreference.Mode.off)
                    Text("Custom", comment: "Auto-Pan: chosen views").tag(AutoPanPreference.Mode.custom)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .settingsAnchor("autoPan")
            if preference.mode == .custom {
                surfaceToggle(.mirror, "Mirror")
                surfaceToggle(.extend, "Extend")
                surfaceToggle(.panes, "Window Mode Panes")
                surfaceToggle(.overview, "Display Overview")
                surfaceToggle(.floats, "Floating Windows")
            }
        } header: {
            Text("Auto-Pan")
        } footer: {
            Text("When you take the Mac pointer to the edge of a zoomed-in view, the view moves so you can keep going. It follows a pointer you move in Trackpad mode or with precision movement, and scrolls while a finger, mouse or trackpad pointer is held at the edge. It only moves while there is more of the Mac to show, and only for the pointer you move from this device. Window Mode Panes covers window and Full Desktop panes. Apple Pencil never moves the view. Panning and zooming by hand always work.")
        }
    }

    private func surfaceToggle(_ surface: AutoPanSurface, _ title: LocalizedStringKey) -> some View {
        Toggle(title, isOn: Binding(
            get: { preference.custom.contains(surface) },
            set: { on in
                controlStore.update {
                    if on { $0.autoPan.custom.insert(surface) } else { $0.autoPan.custom.remove(surface) }
                }
            }))
    }
}

// MARK: - Controls

private struct ControlSettingsPage: View {
    @AppStorage(WorkspaceModel.bringStripWindowsForwardKey) private var bringStripWindowsForward = false
    @AppStorage(StagePeekExpandedLayout.storageKey) private var expandedLayout = StagePeekExpandedLayout.gallery.rawValue
    @AppStorage(WorkspaceModel.defaultPlacementKey) private var defaultPlacement = WorkspacePlacement.pane.rawValue
    @AppStorage(WorkspaceModel.floatingWindowsKey) private var floatingWindowsEnabled = true
    @ObservedObject var controlStore: ReceiverControlStore
    let haptics: ReceiverHaptics
    @State private var confirmingReset = false
    @State private var confirmingFunctionTrayReset = false
    @State private var customEditorRequest: CustomLayoutEditorRequest?
    @State private var deletingCustomLayout: CustomControlLayout?

    private var visibility: PadControlSettingsVisibility {
        PadControlSettingsVisibility(isPad: controlStore.isPad, layout: controlStore.preferences.padControlLayout)
    }

    var body: some View {
        SettingsForm {
            if visibility.showsLayoutPicker {
                padLayoutSection
            }
            if visibility.showsCustomLayouts {
                CustomLayoutListSection(store: controlStore, editorRequest: $customEditorRequest,
                                        deleting: $deletingCustomLayout)
                    .settingsAnchor("customLayouts")
            }
            if visibility.showsEdgePickers {
                standardControlsSection
            }
            Section {
                Toggle("Show Control Tray", isOn: preferenceBinding(controlStore, \.trayEnabled))
                    .disabled(!controlStore.preferences.allowInput)
                    .settingsAnchor("showTray")
                Toggle("Show Keyboard Button", isOn: preferenceBinding(controlStore, \.keyboardButtonEnabled))
                Toggle("Collapse Control Tray", isOn: preferenceBinding(controlStore, \.trayCollapsed))
                Toggle("Auto-hide Control Trays", isOn: preferenceBinding(controlStore, \.autoHideEnabled))
                    .settingsAnchor("autoHide")
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Hold Response", selection: preferenceBinding(controlStore, \.modifierHoldResponse)) {
                        ForEach(ModifierHoldResponse.allCases) { Text($0.title).tag($0) }
                    }
                    .adaptivePickerStyle()
                    SettingNote("How long to touch ⌘ ⌥ ⌃ ⇧ before their shortcuts appear. A quick tap still latches the key; sliding opens the shortcuts at once. Standard is the default.")
                }
                .settingsAnchor("holdResponse")
                if visibility.showsPhoneTrayPlacement {
                    Picker("Landscape Tray Side", selection: preferenceBinding(controlStore, \.preferredLandscapeSide)) {
                        ForEach(LandscapeTraySide.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("landscapeTraySidePicker")
                    .settingsAnchor("trayPlacement")
                }
                // One preference for both layouts: the compact arrow button and
                // the roomy Arrow Keys control.
                if visibility.showsArrowKeys {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Show Arrow Keys", isOn: preferenceBinding(controlStore, \.arrowKeysEnabled))
                        if controlStore.isPad {
                            SettingNote("Shows the Arrow Keys control on the Strip, Overlay or a Custom layout. Tap it for ↑ ← ↓ →.")
                        } else {
                            SettingNote("Tap the arrow button for ↑ ← ↓ →, or swipe it for one press.")
                        }
                    }
                    .settingsAnchor("arrowKeys")
                }
                if visibility.showsPhoneTrayPlacement {
                    if controlStore.preferences.arrowKeysEnabled {
                        Picker("Arrow Keys Side", selection: preferenceBinding(controlStore, \.arrowKeysSide)) {
                            ForEach(LandscapeTraySide.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Avoid Notch", isOn: preferenceBinding(controlStore, \.avoidNotch))
                        SettingNote("Keeps controls clear of the iPhone's notch or Dynamic Island in landscape.")
                        Text("Experimental").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("Control Tray")
            } footer: {
                if controlStore.isPad {
                    Text("Auto-hide fades Overlay and Custom controls after a few seconds without use. The Strip always stays visible.")
                }
            }
            Section {
                Picker("Window Switcher", selection: preferenceBinding(controlStore, \.windowSwitcher)) {
                    ForEach(WindowSwitcherStyle.allCases) { Text($0.title).tag($0) }
                }
                .adaptivePickerStyle()
                .settingsAnchor("windowSwitcher")
                .accessibilityIdentifier("windowSwitcherPicker")
                if controlStore.preferences.windowSwitcher == .stagePeek {
                    Picker("Stage Peek Edge", selection: preferenceBinding(controlStore, \.stagePeekEdge)) {
                        ForEach(StagePeekEdge.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("stagePeekEdgePicker")
                    Toggle("Natural Scrolling", isOn: preferenceBinding(controlStore, \.stagePeekNaturalScrolling))
                        .accessibilityIdentifier("stagePeekNaturalScrolling")
                    Picker("Dock", selection: preferenceBinding(controlStore, \.stagePeekDock)) {
                        ForEach(StagePeekDockStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("stagePeekDockPicker")
                    Picker("Expanded Layout", selection: $expandedLayout) {
                        ForEach(StagePeekExpandedLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .accessibilityIdentifier("stagePeekExpandedLayoutPicker")
                }
                Toggle("Bring Stage Manager Windows Forward", isOn: $bringStripWindowsForward)
                    .accessibilityIdentifier("bringStripWindowsForward")
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Enable Floating Windows", isOn: $floatingWindowsEnabled)
                        .accessibilityIdentifier("enableFloatingWindowsToggle")
                    SettingNote(floatingWindowsEnabled
                                ? "Windows can float over the layout in Window view."
                                : "Windows open as panes or tabs. Windows that were floating are now in the layout.")
                }
                .settingsAnchor("enableFloatingWindows")
                // Off: shows Pane, which is used; the saved choice comes back when it's on again.
                Picker("Default Window Placement", selection: Binding(
                    get: { floatingWindowsEnabled ? defaultPlacement : WorkspacePlacement.pane.rawValue },
                    set: { defaultPlacement = $0 })) {
                    Text("Pane").tag(WorkspacePlacement.pane.rawValue)
                    Text("Floating").tag(WorkspacePlacement.float.rawValue)
                }
                .disabled(!floatingWindowsEnabled)
                .settingsAnchor("defaultWindowPlacement")
                .accessibilityIdentifier("defaultWindowPlacementPicker")
            } header: {
                Text("Window Switcher")
            } footer: {
                Text(controlStore.preferences.windowSwitcher.explanation
                     + " " + String(localized: "Used in Window view.")
                     + (controlStore.preferences.windowSwitcher == .stagePeek
                        ? " " + (controlStore.preferences.stagePeekDock == .compact
                                 ? String(localized: "Compact keeps the windows between the search bar and the buttons below.")
                                 : String(localized: "Normal uses the whole edge.")) : "")
                     + " " + String(localized: "Bring Stage Manager Windows Forward: macOS pauses windows in Stage Manager's side strip; with this on, choosing one also brings it forward on the Mac (its stage changes) so it shows live. Needs control. Off: tap Show on Mac in its pane.")
                     + " " + String(localized: "Default Window Placement: where a window you open from Stage Peek goes, as a pane in the layout or floating over it. Windows already open stay where they are. While dragging a window, draw a circle with it (about a second) to switch between the two, or release it on Float."))
            }
            Section {
                Picker("Control Profile", selection: Binding(
                    get: { controlStore.preferences.activeControlProfile },
                    set: { profile in
                        controlStore.update { $0.activeControlProfile = profile }
                        haptics.play(.profileChange)
                    })) {
                    ForEach(ControlProfileSlot.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor("controlProfile")
                NavigationLink("Edit Current Profile") {
                    ControlProfileEditor(store: controlStore, haptics: haptics)
                }
                Button("Reset Profile to Default", role: .destructive) {
                    confirmingReset = true
                }
            } header: {
                Text("Control Profile")
            } footer: {
                Text("Which controls appear, and the shortcuts each modifier chord offers.")
            }
            Section {
                Toggle("Show Function Tray", isOn: preferenceBinding(controlStore, \.functionTrayEnabled))
                    .disabled(!controlStore.preferences.allowInput)
                    .settingsAnchor("functionTray")
                if visibility.showsPhoneTrayPlacement {
                    Picker("Function Tray Position", selection: preferenceBinding(controlStore, \.functionTrayPosition)) {
                        ForEach(FunctionTrayPosition.allCases) { Text($0.title).tag($0) }
                    }
                    .adaptivePickerStyle()
                }
                Picker("Function Profile", selection: Binding(
                    get: { controlStore.preferences.activeFunctionTrayProfile },
                    set: { profile in
                        controlStore.update { $0.activeFunctionTrayProfile = profile }
                        haptics.play(.profileChange)
                    })) {
                    ForEach(ControlProfileSlot.allCases) { Text($0.title).tag($0) }
                }
                NavigationLink("Edit Function Tray") {
                    FunctionTrayEditor(store: controlStore, slot: controlStore.preferences.activeFunctionTrayProfile)
                }
                Button("Reset Function Tray to Default", role: .destructive) {
                    confirmingFunctionTrayReset = true
                }
            } header: {
                Text("Function Tray")
            } footer: {
                if visibility.showsPhoneTrayPlacement {
                    Text("A second, independent tray of one-tap shortcuts (Undo, Redo, …), separate from the control tray above. \"Same Side\" groups it with the control tray; \"Opposite Side\" puts it on the other edge of the screen.")
                } else {
                    Text("A second, independent set of one-tap shortcuts (Undo, Redo, …), separate from the control tray.")
                }
            }
        }
        .navigationTitle(MobileSettingsCategory.controls.title)
        .modifier(CustomLayoutPresentations(store: controlStore, editorRequest: $customEditorRequest,
                                            deleting: $deletingCustomLayout))
        .confirmationDialog("Reset \(controlStore.preferences.activeControlProfile.title)?",
                            isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Profile", role: .destructive) {
                controlStore.update { $0.resetProfile($0.activeControlProfile) }
                haptics.play(.reset)
            }
        } message: {
            Text("This restores its tray layout and shortcut palettes. Other receiver settings stay unchanged.")
        }
        .confirmationDialog("Reset \(controlStore.preferences.activeFunctionTrayProfile.title)?",
                            isPresented: $confirmingFunctionTrayReset, titleVisibility: .visible) {
            Button("Reset Function Tray", role: .destructive) {
                controlStore.update { $0.resetFunctionTrayProfile($0.activeFunctionTrayProfile) }
                haptics.play(.reset)
            }
        } message: {
            Text("This restores its default Undo/Redo layout. Other receiver settings stay unchanged.")
        }
    }

    /// Which standard controls the Strip/Overlay rail shows — one model
    /// (`PadStandardControlVisibility`) for all of them. Settings is always
    /// there; modifiers come from the Control Profile.
    private var standardControlsSection: some View {
        Section {
            ForEach(PadStandardControl.allCases) { control in
                Toggle(control.title, isOn: Binding(
                    get: { controlStore.preferences.padStandardControls.isVisible(control) },
                    set: { visible in controlStore.update { $0.padStandardControls.setVisible(visible, control) } }))
            }
        } header: {
            Text("Standard Controls")
        } footer: {
            Text("Shown on the Strip and Overlay rail, grouped as system actions, then keys, then view controls. Settings always stays on the rail. Move View also needs Allow Local View Navigation, and Arrow Keys needs Show Arrow Keys.")
        }
        .settingsAnchor("standardControls")
    }

    /// iPad only (see `PadControlSettingsVisibility`).
    @ViewBuilder
    private var padLayoutSection: some View {
        Section {
            Picker("Control Layout", selection: Binding(
                get: { controlStore.preferences.padControlLayout },
                set: { mode in
                    controlStore.update { preferences in
                        preferences.padControlLayout = mode
                        // Custom always has something to show.
                        if mode == .custom, preferences.customLayouts.isEmpty {
                            preferences.createCustomLayout()
                        }
                    }
                })) {
                ForEach(PadControlLayoutMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            // A segmented picker shows no label, so UI tests find it by this identifier.
            .accessibilityIdentifier("controlLayoutPicker")
            .settingsAnchor("controlLayout")
            if visibility.showsEdgePickers {
                Picker("Main Controls", selection: preferenceBinding(controlStore, \.padMainEdge)) {
                    ForEach(ControlEdge.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor("controlEdges")
                Picker("Function Controls", selection: preferenceBinding(controlStore, \.padFunctionEdge)) {
                    ForEach(ControlEdge.allCases) { Text($0.title).tag($0) }
                }
            }
            if visibility.showsEdgePickers {
                Picker("Palette Style", selection: preferenceBinding(controlStore, \.padOverlayPaletteStyle)) {
                    ForEach(PadPaletteStyle.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor("paletteStyle")
            }
            if visibility.showsControlHints {
                Toggle("Show Control Hints", isOn: preferenceBinding(controlStore, \.padShowControlHints))
                    .settingsAnchor("controlHints")
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Control Size")
                    Spacer()
                    Text(controlStore.preferences.padControlScale, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if controlStore.preferences.padControlScale != PadControlScale.defaultValue {
                        Button("Reset") { controlStore.update { $0.padControlScale = PadControlScale.defaultValue } }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
                }
                Slider(value: Binding(
                    get: { controlStore.preferences.padControlScale },
                    set: { value in controlStore.update { $0.padControlScale = PadControlScale.clamped(value) } }),
                       in: PadControlScale.range, step: 0.05) {
                    Text("Control Size")
                } minimumValueLabel: {
                    Image(systemName: "circle.fill").font(.system(size: 8)).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "circle.fill").font(.system(size: 16)).accessibilityHidden(true)
                }
                .accessibilityValue(Text(controlStore.preferences.padControlScale, format: .percent.precision(.fractionLength(0))))
            }
            .settingsAnchor("controlSize")
        } header: {
            Text("Control Layout")
        } footer: {
            switch controlStore.preferences.padControlLayout {
            case .strip:
                Text("A solid rail at the edge of the screen holds the controls, and your Mac fits beside it.")
            case .overlay:
                Text("Your Mac uses the whole screen and the controls float over it.")
            case .custom:
                Text("Place every control yourself, with separate landscape and portrait layouts.")
            }
        }
    }
}

// MARK: - Audio

private struct AudioSettingsPage: View {
    @ObservedObject var receiver: StreamReceiver
    @ObservedObject var controlStore: ReceiverControlStore

    var body: some View {
        SettingsForm {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Audio", isOn: Binding(
                        get: { controlStore.preferences.audioPreferred },
                        set: { value in
                            controlStore.update { $0.audioPreferred = value }
                            receiver.requestAudioEnabled(value)
                        }))
                        .disabled(!receiver.connected || !receiver.macSupportsAudio)
                        .settingsAnchor("audio")
                    SettingNote("Plays a copy of what the Mac is playing. It keeps playing there too — this never changes the Mac's output device.")
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("A/V Sync")
                        Spacer()
                        Text(avSyncOffsetLabel(controlStore.preferences.avSyncOffsetMs))
                            .foregroundStyle(.secondary)
                        if controlStore.preferences.avSyncOffsetMs != 0 {
                            Button("Reset") {
                                controlStore.update { $0.avSyncOffsetMs = 0 }
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                        }
                    }
                    Slider(value: Binding(
                        get: { Double(controlStore.preferences.avSyncOffsetMs) },
                        set: { value in
                            let stepped = Int((value / Double(AVSyncOffset.stepMs)).rounded()) * AVSyncOffset.stepMs
                            controlStore.update { $0.avSyncOffsetMs = AVSyncOffset.clamped(stepped) }
                        }),
                        in: Double(AVSyncOffset.range.lowerBound)...Double(AVSyncOffset.range.upperBound),
                        step: Double(AVSyncOffset.stepMs))
                    .accessibilityLabel(Text("A/V Sync"))
                    .accessibilityValue(avSyncOffsetLabel(controlStore.preferences.avSyncOffsetMs))
                    SettingNote("Adjust if sound plays slightly before or after the picture.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Button("Resync") {
                        receiver.resync()
                    }
                    .disabled(!receiver.connected || !receiver.audioEnabled)
                    SettingNote("If audio drifts or stutters, Resync re-establishes timing without reconnecting. It doesn't change your A/V Sync adjustment above.")
                }
            }
            .disabled(!controlStore.preferences.audioPreferred)
        }
        .navigationTitle(MobileSettingsCategory.audio.title)
    }

    private func avSyncOffsetLabel(_ ms: Int) -> String {
        ms == 0 ? "0 ms" : (ms > 0 ? "+\(ms) ms" : "\(ms) ms")
    }
}

// MARK: - Connections

private struct ConnectionSettingsPage: View {
    @ObservedObject var receiver: StreamReceiver
    @Environment(\.keepSessionOnHome) private var keepSessionOnHome

    /// The route the established connection is on now (`StreamReceiver.connectionPath`).
    private var activeConnection: ActiveConnectionStatus {
        ActiveConnectionStatus.current(connected: receiver.connected,
                                       connecting: receiver.session.phase == .connecting || receiver.session.phase == .reconnecting,
                                       path: receiver.connectionPath)
    }

    var body: some View {
        SettingsForm {
            Section("Status") {
                LabeledContent("Connection",
                               value: receiver.canonicalPhaseTitle)
                                   .settingsAnchor("connectionStatus")
                ActiveConnectionRow(status: activeConnection)
                    .settingsAnchor("activeConnection")
                if receiver.videoSize != .zero {
                    LabeledContent("Stream",
                                   value: "\(Int(receiver.videoSize.width))×\(Int(receiver.videoSize.height)) @ \(receiver.fps) fps")
                }
                if let keepSessionOnHome {
                    VStack(alignment: .leading, spacing: 4) {
                        Button("Back to Home — Keep Connected") { keepSessionOnHome() }
                            .accessibilityIdentifier("homeKeepConnected")
                        SettingNote("The Mac keeps this display while you're on Home. Resume from Home.")
                    }
                }
                if receiver.connected {
                    Button("Disconnect", role: .destructive) {
                        receiver.disconnect()
                    }
                }
            }
            Section {
                Label("USB: plug in the cable, run the Mac app — it connects automatically through the wire (lowest latency).",
                      systemImage: "cable.connector")
                Label("Wi-Fi: both devices on the same network, then pick this \(deviceKind) in the Mac app's Connection menu.",
                      systemImage: "wifi")
                Label("Remote: on another network, turn on Tailscale on both devices and save the Mac's address in Remote Access.",
                      systemImage: "network")
                Label("Rotate the \(deviceKind) for a vertical second monitor.",
                      systemImage: "rectangle.portrait.rotate")
                Label("Touch: tap to click, swipe to scroll, press and move to drag, hold to right-click.",
                      systemImage: "hand.tap")
            } header: {
                Text("How to connect")
            }
        }
        .navigationTitle(MobileSettingsCategory.connections.title)
    }
}

/// Active Connection: AWDL, LAN, USB, Thunderbolt or Remote, with a line on what it is. Read
/// only; it follows the live path as it changes.
private struct ActiveConnectionRow: View {
    let status: ActiveConnectionStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent {
                Label(status.label, systemImage: status.symbol)
            } label: {
                Text("Active Connection", comment: "Settings: the route the connection is on now")
            }
            if let detail = status.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("activeConnection")
    }
}

// MARK: - Paired Macs

private struct PairedMacsSettingsPage: View {
    let receiver: StreamReceiver
    @State private var trustRefresh = 0
    @State private var forgetConfirmation = PeerForgetPrompt()
    @State private var cleanupCandidates: [KnownDeviceCleanup.Entry] = []

    /// Old copies: same Mac name as a newer pairing, not the Mac connected now.
    private var supersededPeers: [KnownDeviceCleanup.Entry] {
        let dates = TrustStore.shared.pinnedPeerDates()
        let current = receiver.connectedMacPeerID
        return KnownDeviceCleanup.superseded(TrustStore.shared.pinnedPeers().map {
            KnownDeviceCleanup.Entry(id: $0.peerID, name: $0.displayName, paired: dates[$0.peerID], inUse: $0.peerID == current)
        })
    }

    var body: some View {
        SettingsForm {
            let old = supersededPeers
            if !old.isEmpty {
                Section {
                    Button("Clean Up \(old.count) Old \(old.count == 1 ? "Entry" : "Entries")…") { cleanupCandidates = old }
                } footer: {
                    Text("Earlier pairings of the same Mac that can't connect any more. The newest pairing of each Mac stays.")
                }
            }
            Section {
                let peers = TrustStore.shared.pinnedPeers()
                if peers.isEmpty {
                    Text("No paired Macs").foregroundStyle(.secondary)
                } else {
                    AutomaticallyAllowConnectionsToggle()
                        .settingsAnchor("pairedMacs")
                    ForEach(peers, id: \.peerID) { peer in
                        HStack {
                            // Same-named Macs: the short ID from each Mac's key tells them apart
                            // (the Mac shows its own in Settings ▸ General).
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.displayName)
                                if let user = PairedMacUserName.name(peerID: peer.peerID) {
                                    Text(verbatim: user).font(.caption).foregroundStyle(.secondary)
                                }
                                if let id = TrustStore.shared.shortID(peerID: peer.peerID) {
                                    Text("ID \(id)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                        .accessibilityLabel(Text("ID \(id.map(String.init).joined(separator: " "))"))
                                }
                            }
                            .accessibilityElement(children: .combine)
                            Spacer()
                            Button("Forget…", role: .destructive) {
                                forgetConfirmation.request(peerID: peer.peerID, name: peer.displayName)
                            }
                            .buttonStyle(.borderless)
                        }
                        IncomingSessionPolicyPicker(peerID: peer.peerID, receiver: receiver)
                            .font(.subheadline)
                        RequestInputAutomaticallyToggle(peerID: peer.peerID)
                    }
                }
            } footer: {
                Text("Connection Requests: Default follows Automatically Allow Connections. Blocking keeps the Mac paired. Request Control Automatically lets a touch on the Mac's screen ask that Mac for control without tapping Request Control first — the Mac still decides.")
            }
            .id(trustRefresh)
        }
        .navigationTitle(MobileSettingsCategory.pairedMacs.title)
        .alert("Forget \u{201C}\(forgetConfirmation.candidate?.name ?? "This Mac")\u{201D}?",
               isPresented: Binding(get: { forgetConfirmation.isPresented },
                                    set: { if !$0 { forgetConfirmation.cancel() } })) {
            Button("Forget", role: .destructive) {
                forgetConfirmation.confirm { peerID in
                    receiver.forgetPeer(peerID)
                    receiver.pairingPrompt.cancel()
                    trustRefresh &+= 1
                }
            }
            Button("Cancel", role: .cancel) { forgetConfirmation.cancel() }
        } message: {
            Text("You'll need to pair with this Mac again before connecting.")
        }
        .confirmationDialog("Remove \(cleanupCandidates.count) old \(cleanupCandidates.count == 1 ? "entry" : "entries")?",
                            isPresented: Binding(get: { !cleanupCandidates.isEmpty }, set: { if !$0 { cleanupCandidates = [] } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                let still = Set(supersededPeers.map(\.id))
                for e in cleanupCandidates where still.contains(e.id) { receiver.forgetPeer(e.id) }
                cleanupCandidates = []
                trustRefresh &+= 1
            }
            Button("Cancel", role: .cancel) { cleanupCandidates = [] }
        } message: {
            Text(cleanupCandidates.map { e in
                e.name + (e.paired.map { " · paired " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
            }.joined(separator: "\n"))
        }
    }
}

/// Per-Mac opt-in for sending the input request from a blocked touch. Kept
/// separate from the connection policy on purpose.
private struct RequestInputAutomaticallyToggle: View {
    let peerID: String
    @State private var enabled = false

    var body: some View {
        Toggle("Request Control Automatically", isOn: Binding(
            get: { enabled },
            set: { value in
                enabled = value
                InputAutoRequestStore.setEnabled(value, peerID: peerID)
            }))
        .font(.subheadline)
        .onAppear { enabled = InputAutoRequestStore.isEnabled(peerID: peerID) }
    }
}

// MARK: - Remote Access

/// The same page with or without a paired Mac: before one is paired it still
/// shows what to set up and how to pair over Remote, not a dead end.
private struct RemoteAccessSettingsPage: View {
    let receiver: StreamReceiver

    var body: some View {
        RemoteAccessSettingsView(receiver: receiver)
    }
}

// MARK: - Permissions

private struct PermissionsSettingsPage: View {
    var body: some View {
        SettingsForm {
            Section {
                Button("Open iOS Settings for MeowDisplay") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .settingsAnchor("localNetwork")
            } footer: {
                Text("Wi-Fi mode needs Local Network access. If your Mac can't find this \(deviceKind), enable it under Settings → Privacy & Security → Local Network → MeowDisplay. USB mode works without it.")
            }
        }
        .navigationTitle(MobileSettingsCategory.permissions.title)
    }
}

// MARK: - Diagnostics

private struct DiagnosticsSettingsPage: View {
    let receiver: StreamReceiver
    @AppStorage("showAnalytics") private var showAnalytics = false
    @AppStorage("metalRenderer") private var metalRenderer = false
    @AppStorage(StreamDiagnosticsSwitch.defaultsKey) private var streamDiagnostics = false

    var body: some View {
        SettingsForm {
            Section {
                NavigationLink {
                    DiagnosticsLogView()
                } label: {
                    Label("Connection Log", systemImage: "doc.text.magnifyingglass")
                }
            } footer: {
                Text("What this \(deviceKind) saw while connecting: sessions, restarts, decoder trouble. No screen content and nothing leaves the \(deviceKind) unless you share it. Attach it to a GitHub issue if a connection won't come up.")
            }
            Section {
                Toggle("Performance Overlay", isOn: $showAnalytics)
                    .settingsAnchor("performanceOverlay")
                Toggle(isOn: $metalRenderer) {
                    HStack(spacing: 6) {
                        Text("Metal Renderer")
                        Text("Experimental")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                            .foregroundStyle(.orange)
                    }
                }
                .settingsAnchor("metalRenderer")
            } header: {
                Text("Analytics")
            } footer: {
                Text("The overlay shows FPS, bitrate, frame timing, stalls, and latency graphs at the bottom of the screen while streaming. The experimental Metal renderer decodes and presents frames manually — it adds decode and true on-glass latency metrics to the overlay, but in our measurements the system video layer displays frames faster. Leave it off unless you're debugging.")
            }
            Section {
                Toggle("Streaming Diagnostics", isOn: $streamDiagnostics)
                    .onChange(of: streamDiagnostics) { on in StreamDiagnosticsSwitch.shared.set(on) }
                if streamDiagnostics {
                    NavigationLink {
                        StreamDiagnosticsDetailView(receiver: receiver)
                    } label: {
                        Label("Stages and Verdict", systemImage: "gauge.with.dots.needle.33percent")
                    }
                }
            } footer: {
                Text("Measures each stage of the stream on this \(deviceKind) and names the stage that limits it when the evidence is clear. Off by default. Exports hold aggregate numbers only and are shared only when you choose to.")
            }
        }
        .onAppear { StreamDiagnosticsSwitch.shared.set(streamDiagnostics) }
        .navigationTitle(MobileSettingsCategory.diagnostics.title)
    }
}

// MARK: - About

private struct AboutSettingsPage: View {
    // Cat Mode (hidden easter egg — nine taps on the version row). Local-only
    // presentation state: never synced, never on the wire. Demo Mode passes
    // the demo domain, so its taps never reach the real Cat Mode state.
    @AppStorage private var catModeUnlocked: Bool
    @AppStorage private var catModeEnabledStorage: Bool
    @AppStorage private var catModeTapCount: Int

    init(defaults: UserDefaults = .standard) {
        _catModeUnlocked = AppStorage(wrappedValue: false, CatMode.unlockedDefaultsKey, store: defaults)
        _catModeEnabledStorage = AppStorage(wrappedValue: false, CatMode.enabledDefaultsKey, store: defaults)
        _catModeTapCount = AppStorage(wrappedValue: 0, CatMode.tapCountDefaultsKey, store: defaults)
    }
    @State private var showCatModeUnlockedAlert = false
    @State private var showWhatsNew = false

    /// This release's notes, or the newest there are.
    private var whatsNewRelease: WhatsNewRelease? {
        WhatsNewPolicy.releaseKey(marketingVersion: WhatsNewStore.bundleMarketingVersion)
            .flatMap(WhatsNewCatalog.release) ?? WhatsNewCatalog.latest
    }

    private var catModeEnabled: Bool {
        CatMode.resolveEnabled(requestedEnabled: catModeEnabledStorage, unlocked: catModeUnlocked)
    }

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Version", value: AppVersion.current)
                    .settingsAnchor("version")
                    // Hidden unlock gesture: nine taps here (a cat's nine
                    // lives) reveals Cat Mode below. No visible affordance
                    // before unlock.
                    .contentShape(Rectangle())
                    .onTapGesture { registerCatModeTap() }
                if let release = whatsNewRelease {
                    Button {
                        showWhatsNew = true
                    } label: {
                        Label("What's New", systemImage: "sparkles")
                    }
                    .settingsAnchor("whatsNew")
                    .sheet(isPresented: $showWhatsNew, onDismiss: {
                        // Read here: Home doesn't show this release again.
                        if release.version == WhatsNewPolicy.releaseKey(marketingVersion: WhatsNewStore.bundleMarketingVersion) {
                            WhatsNewStore().markSeen(release.version)
                        }
                    }) {
                        WhatsNewView(release: release, platform: WhatsNewPlatform.current) { showWhatsNew = false }
                    }
                }
                if let review = AppStore.writeReviewURL {
                    // Opens the App Store's review page. Nothing is asked for
                    // in the app and nothing remembers whether you rated.
                    Link(destination: review) {
                        Label("Rate MeowDisplay", systemImage: "star")
                    }
                    .settingsAnchor("rate")
                }
                Link(destination: ProjectLinks.gitHub) {
                    Label("MeowDisplay on GitHub", systemImage: "link")
                }
                Link(destination: ProjectLinks.privacyPolicy) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                if let support = ProjectLinks.support {
                    Link(destination: support) {
                        Label("Support MeowDisplay", systemImage: "heart")
                    }
                }
                if catModeUnlocked {
                    Toggle(isOn: Binding(
                        get: { catModeEnabled },
                        set: { catModeEnabledStorage = CatMode.resolveEnabled(requestedEnabled: $0, unlocked: catModeUnlocked) })) {
                        Label("Cat Mode", systemImage: "pawprint.fill")
                    }
                }
            } header: {
                HStack(spacing: 4) {
                    Text("About")
                    if catModeEnabled {
                        Image(systemName: "pawprint.fill").accessibilityHidden(true)
                    }
                }
            } footer: {
                Text(ProjectLinks.tagline)
            }
            Section {
                Link(destination: macAppURL) {
                    Label("Get the Mac app", systemImage: "arrow.down.circle")
                }
            } footer: {
                Text("MeowDisplay needs the Mac app running on a Mac on the same cable or Wi-Fi network. Download it here if you haven't yet.")
            }
            Section {
                Label("Shake the \(deviceKind) to open Settings anytime", systemImage: "gearshape")
            } header: {
                Text("Tip")
            }
        }
        .navigationTitle(MobileSettingsCategory.about.title)
        .alert("Cat Mode unlocked 🐾", isPresented: $showCatModeUnlockedAlert) {
            Button("Nice", role: .cancel) {}
        }
    }

    private func registerCatModeTap() {
        let result = CatMode.registerTap(tapCount: catModeTapCount, alreadyUnlocked: catModeUnlocked)
        catModeTapCount = result.tapCount
        if result.justUnlocked {
            catModeUnlocked = true
            showCatModeUnlockedAlert = true
        }
    }
}

// MARK: - Developer

#if DEBUG
/// Settings ▸ Developer ▸ Route Policy (`RouteTestPolicy`): the route this receiver's sessions
/// must take, requested beside actual. Until the app quits; never saved.
private struct RouteTestPolicySection: View {
    @ObservedObject var receiver: StreamReceiver
    @State private var policy = RouteTestPolicy.current

    var body: some View {
        Section {
            Picker("Route Policy", selection: $policy) {
                ForEach(RouteTestPolicy.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("routePolicyPicker")
            .onChange(of: policy) { newValue in
                receiver.applyRouteTestPolicy(newValue)
            }
            LabeledContent("Actual Route", value: actualRoute)
                .accessibilityIdentifier("routePolicyActual")
            Button("Reset to Automatic") { policy = .automatic }
                .disabled(policy == .automatic)
        } header: {
            Text("Route Policy")
        } footer: {
            Text("Until the app quits. A remote policy stops advertising on the local network and refuses a connection on any other path. Tests set it with MEOW_ROUTE_POLICY.")
        }
    }

    private var actualRoute: String {
        guard receiver.connected, receiver.connectionPath != nil, let seen = RouteTestPolicy.lastObserved else {
            return "Not Connected"
        }
        return seen.label
    }
}

private struct DeveloperSettingsPage: View {
    let receiver: StreamReceiver
    @AppStorage("notchDebugOverlay") private var notchDebugOverlayEnabled = false
    // Developer / Audio Diagnostics (receiver-side AAC investigation): a
    // physical iPhone's sandboxed UserDefaults can't receive a Mac
    // terminal's `defaults write`, so these need an in-app control during a
    // real on-device retest — see `StreamReceiver`'s matching keys, all read
    // fresh (never latched) so a toggle here takes effect immediately.
    @AppStorage("audioPlaybackPath") private var audioPlaybackPath = "pcmEngine"
    @AppStorage("audioPCMSchedulingMode") private var audioPCMSchedulingMode = "continuous"
    @AppStorage("audioReceiverLocalDecode") private var audioReceiverLocalDecode = false
    @AppStorage("audioReceiverDumpEnabled") private var audioReceiverDumpEnabled = false
    @AppStorage("audioAACIntegrityLogging") private var audioAACIntegrityLogging = false
    @AppStorage(CatMode.unlockedDefaultsKey) private var catModeUnlocked = false
    @AppStorage(CatMode.enabledDefaultsKey) private var catModeEnabledStorage = false
    @AppStorage(CatMode.tapCountDefaultsKey) private var catModeTapCount = 0

    var body: some View {
        SettingsForm {
            RouteTestPolicySection(receiver: receiver)
            Section {
                Toggle("Notch Debug Overlay", isOn: $notchDebugOverlayEnabled)
                    .settingsAnchor("notchDebug")
            } footer: {
                Text("Draws the computed unsafe/obstacle regions (red) and the raw vs. Avoid-Notch-adjusted control tray frame (yellow/green) directly over the stream.")
            }
            Section {
                LabeledContent("Production Codec", value: "AAC")
                Picker("Playback Path", selection: $audioPlaybackPath) {
                    Text("PCM Engine").tag("pcmEngine")
                    Text("Legacy SampleBuffer Renderer").tag("legacyRenderer")
                }
                .onChange(of: audioPlaybackPath) { path in
                    Log.info("audioTrace: playbackPath=\(path)")
                }
                .settingsAnchor("audioDiagnostics")
                Picker("PCM Scheduling", selection: $audioPCMSchedulingMode) {
                    Text("Continuous").tag("continuous")
                    Text("Precise Scheduled").tag("preciseScheduled")
                }
                .onChange(of: audioPCMSchedulingMode) { mode in
                    Log.info("audioTrace: audioPCMSchedulingMode=\(mode)")
                }
                Toggle("Receiver Local AAC Decode", isOn: $audioReceiverLocalDecode)
                    .onChange(of: audioReceiverLocalDecode) { enabled in
                        Log.info("audioTrace: audioReceiverLocalDecode=\(enabled)")
                    }
                Toggle("AAC Integrity Logging", isOn: $audioAACIntegrityLogging)
                    .onChange(of: audioAACIntegrityLogging) { enabled in
                        Log.info("audioTrace: audioAACIntegrityLogging=\(enabled)")
                    }
                Toggle("Audio Comparison Dump", isOn: $audioReceiverDumpEnabled)
                    .onChange(of: audioReceiverDumpEnabled) { enabled in
                        Log.info("audioTrace: audioReceiverDumpEnabled=\(enabled)")
                    }
                Button("Reset Audio Diagnostics", role: .destructive) {
                    audioPlaybackPath = "pcmEngine"
                    audioPCMSchedulingMode = "continuous"
                    audioReceiverLocalDecode = false
                    audioAACIntegrityLogging = false
                    audioReceiverDumpEnabled = false
                    Log.info("audioTrace: audio diagnostics reset to defaults")
                }
            } header: {
                Text("Audio Diagnostics")
            } footer: {
                Text("PCM Engine is the default production audio path: AAC is still the only thing sent over the network, decoded on this \(deviceKind) and played through AVAudioEngine. Legacy SampleBuffer Renderer is the older AVSampleBufferAudioRenderer path, kept as a fallback/reference. PCM Scheduling controls how PCM Engine schedules buffers: Continuous (default) chains them on the player's own timeline after one startup anchor; Precise Scheduled independently re-targets every buffer from its own capture timestamp — this reintroduces electrical/robotic noise and exists only for A/B comparison. Receiver Local AAC Decode independently decodes received AAC and logs decode anomalies (clipping, discontinuities, NaN/Inf). AAC Integrity Logging adds a periodic checksum you can compare against the Mac's own log for the same packet. Audio Comparison Dump writes ~5s of the locally-decoded audio to a file in this app's Documents folder (Files app → On My \(deviceKind) → MeowDisplay) once Local AAC Decode is also on. All diagnostics off by default; a fresh Audio Off→On or reconnect applies a change.")
            }
            Section {
                WakeTestingView()
            } header: {
                Text("Wake Testing")
            } footer: {
                Text("Sends a standard Wake-on-LAN magic packet to an already-paired Mac's last-learned local network address. Same-LAN only — this never uses Remote/Tailscale.")
            }
            Section {
                PromoteInteractiveWakeView(receiver: receiver)
            } header: {
                Text("Promote Interactive Wake")
            } footer: {
                Text("Manual diagnostic, not automated: asks the connected Mac to declare remote user activity, to test whether that promotes a dark/network wake into a full interactive wake.")
            }
            Section {
                Button("Reset Cat Mode", role: .destructive) {
                    catModeUnlocked = false
                    catModeEnabledStorage = false
                    catModeTapCount = 0
                }
            } header: {
                Text("Cat Mode")
            } footer: {
                Text("Re-locks the About/version row's nine-tap easter egg for retesting the unlock flow.")
            }
        }
        .navigationTitle(MobileSettingsCategory.developer.title)
    }
}
#endif

/// Back to Home — Keep Connected (#121): set only while a real session is on screen.
private struct KeepSessionOnHomeKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}
extension EnvironmentValues {
    var keepSessionOnHome: (@MainActor () -> Void)? {
        get { self[KeepSessionOnHomeKey.self] }
        set { self[KeepSessionOnHomeKey.self] = newValue }
    }
}

/// The connected Mac's client, for Lock This Mac in Settings (absent in the demo).
private struct LockMacClientKey: EnvironmentKey { static let defaultValue: WorkspaceModel? = nil }
extension EnvironmentValues {
    var lockMacClient: WorkspaceModel? {
        get { self[LockMacClientKey.self] }
        set { self[LockMacClientKey.self] = newValue }
    }
}

/// Stage Manager on the Mac (Window mode): its side strip pauses windows, so their panes stand
/// still. Turn it off here (confirmed; MeowDisplay turns it back on when Window mode ends) or on.
/// Needs control; shows what the Mac reports.
private struct StageManagerSection: View {
    @ObservedObject var workspace: WorkspaceModel
    /// The Mac's confirmed control state. Without control the buttons ask for it in place, and this
    /// screen stays put while the Mac's owner decides; the switch itself is tapped again after.
    let control: InlineControlRequest
    @State private var confirmingOff = false
    private var granted: Bool { control.state == .allowed }

    var body: some View {
        if let on = workspace.stageManagerIsOn {
            Section {
                LabeledContent("Stage Manager on the Mac", value: on ? String(localized: "On") : String(localized: "Off"))
                    .accessibilityIdentifier("stageManagerState")
                    .settingsAnchor("stageManager")
                switch workspace.remote?.stageManagerControl {
                case "setup"?:
                    SettingNote("To switch it from here, open MeowDisplay's Settings on the Mac ▸ System ▸ Stage Manager and choose Set Up Automatically.")
                default:
                    if granted {
                        if on {
                            Button("Turn Off Stage Manager") { confirmingOff = true }
                                .accessibilityIdentifier("stageManagerOff")
                        } else {
                            Button("Turn On Stage Manager") { workspace.turnOnStageManager() }
                                .accessibilityIdentifier("stageManagerOn")
                        }
                    } else {
                        Button(control.gatedLabel) { control.request() }
                            .disabled(control.state == .requesting || control.state == .requestsDisabled)
                            .accessibilityIdentifier(on ? "stageManagerOff" : "stageManagerOn")
                            .accessibilityHint(on ? "Turning Stage Manager off needs control of the Mac. Asks the Mac for control."
                                                  : "Turning Stage Manager on needs control of the Mac. Asks the Mac for control.")
                    }
                    if workspace.remote?.stageManagerControl == "failed" {
                        Text("The Mac didn't change it. Try again, or switch it in Control Center on the Mac.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !granted {
                        Text(Self.controlNote(control.state, on: on)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Stage Manager's side strip pauses the windows in it, so their panes stand still. With it off they show live. If MeowDisplay turned it off, it turns it back on when Window mode ends.")
            }
            .confirmationDialog("Turn off Stage Manager on the Mac?", isPresented: $confirmingOff, titleVisibility: .visible) {
                Button("Turn Off") { workspace.turnOffStageManager() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Windows in its side strip then show live here. MeowDisplay turns Stage Manager back on when Window mode ends.")
            }
        }
    }
}

extension StageManagerSection {
    /// Why the switch isn't offered yet, in words for each control state.
    static func controlNote(_ state: SessionInputWireState, on: Bool) -> String {
        let action = on ? String(localized: "Turning Stage Manager off") : String(localized: "Turning Stage Manager on")
        switch state {
        case .requesting: return String(localized: "Awaiting approval on the Mac… Then tap Turn \(on ? "Off" : "On") Stage Manager.")
        case .notAllowed: return String(localized: "The Mac didn't allow control. \(action) needs it; Request Control to ask again.")
        case .requestsDisabled: return String(localized: "This Mac doesn't take control requests from this device, so it can't be switched from here.")
        default: return String(localized: "\(action) needs control of the Mac.")
        }
    }
}

/// Lock This Mac: macOS's own lock screen on the Mac, so its login password is needed to go on.
/// Needs control: without it, the confirmation offers Request Control & Lock Mac, which locks
/// only after the Mac allows control (`LockMacFlow`). Shows what the Mac reports, never assumes it worked.
private struct LockMacSection: View {
    @ObservedObject var workspace: WorkspaceModel

    var body: some View {
        if workspace.canLockMac {
            Section {
                Button(workspace.lockMacStatus == .locking ? String(localized: "Locking…") : String(localized: "Lock Mac")) {
                    workspace.beginLockMac()
                }
                .disabled(workspace.lockMacBusy)
                .accessibilityIdentifier("lockMac")
                if workspace.lockFlow.isAwaiting {
                    Button("Stop Waiting") { workspace.cancelLockMac() }
                        .accessibilityHint("Stops waiting for the Mac. Nothing is locked.")
                }
                if let line = workspace.lockMacStatusLine {
                    Text(line).font(.footnote)
                        .foregroundStyle(workspace.lockMacStatus == .done(.locked) ? .primary : .secondary)
                        .accessibilityIdentifier("lockMacStatus")
                }
            } footer: {
                Text("Shows the Mac's lock screen. To use it again, type the Mac's login password. Without control of the Mac, you're offered Request Control first.")
            }
            .lockMacConfirmation(workspace)
        }
    }
}
