import SwiftUI

/// One known/connected receiver's own settings — "Devices → iPhone → device
/// settings" from the milestone spec. Global Mac-wide settings stay on the
/// top-level pages (Streaming/Input/etc.); this page is everything that is
/// specific to THIS peer, keyed by its stable peerID, never by session/name/
/// address. Only ever shows live values reported by the connected receiver
/// (`DeviceSession.receiver*` — see `PhoneInfo`/`StreamReceiver.
/// announceReceiverPreferences`) or the Mac-local, peer-keyed input
/// authorization record; it never fabricates a value for a disconnected
/// device, and offline editing is deliberately NOT offered for the
/// receiver-reported fields below — there is no persisted per-device cache
/// of them, only the connected receiver's own store, so an edit while
/// offline would silently do nothing.
struct ReceiverDeviceDetailView: View {
    @ObservedObject var controller: SenderController
    let peerID: String
    let name: String
    @Environment(\.dismiss) private var dismiss

    /// The paired record (not discovery) decides whether this page is
    /// meaningful: a device that is merely offline keeps its page.
    private var isPaired: Bool {
        controller.knownDeviceEntries.contains { $0.id == peerID }
    }

    private var session: DeviceSession? {
        controller.sessions.first { $0.deviceID == peerID && $0.applicationAuthenticated }
    }

    private var entry: SenderController.ActiveDisplayEntry? {
        controller.activeDisplayEntries.first { $0.peerID == peerID }
    }

    var body: some View {
        Form {
            Section("Overview") {
                if let entry {
                    LabeledContent("Status", value: CanonicalRuntimeStatus.entryStatusText(
                        mode: entry.mode, routeLabel: entry.routeLabel, phase: entry.phase))
                } else {
                    LabeledContent("Status", value: String(localized: "Paired · Offline"))
                }
            }

            if let session {
                displayModeSection(session)
                extendShapeSection(session)
                maxFPSSection(session)
            }

            if let session, session.receiverPreferencesReported {
                receiverControlsSection(session)
                if session.receiverPinchTarget == "app" || session.receiverRotateTarget == "app" {
                    appGestureCommandsSection(session)
                }
                audioSyncSection(session, entry: entry)
                functionTraySection(session)
            } else {
                Section {
                    Text("No compatible device connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                if let session, session.sessionInputGranted {
                    LabeledContent("Current Session", value: String(localized: "Control allowed"))
                    Button("Revoke Control", role: .destructive) {
                        controller.revokeSessionInput(peerID: peerID)
                    }
                } else {
                    LabeledContent("Current Session", value: String(localized: "Off"))
                }
                Picker("Input Requests", selection: Binding(
                    get: { controller.inputPolicy(peerID: peerID) },
                    set: { controller.setInputPolicy($0, peerID: peerID) })) {
                    Text("Ask").tag(PeerInputRequestPolicy.ask)
                    Text("Always Allow Requests").tag(PeerInputRequestPolicy.alwaysAllow)
                    Text("Never Allow Requests").tag(PeerInputRequestPolicy.neverAllow)
                }
                .disabled(!controller.canSetInputPolicy(.alwaysAllow, peerID: peerID)
                    && controller.inputPolicy(peerID: peerID) != .alwaysAllow)
                // Follows the input policy (on with Always Allow Requests) unless turned off here;
                // never widens beyond the policy, and lifting an "off" is refused while a device
                // controls this Mac (like Always Allow).
                Toggle("Allow Lock Screen Control", isOn: Binding(
                    get: { controller.inputPolicy(peerID: peerID) != .neverAllow
                        && controller.lockScreenControlAllowed(peerID: peerID) },
                    set: { controller.setLockScreenControlAllowed($0, peerID: peerID) }))
                    .disabled(controller.inputPolicy(peerID: peerID) == .neverAllow
                        || (controller.anySessionHasEffectiveInput && !controller.lockScreenControlAllowed(peerID: peerID)))
                    .accessibilityIdentifier("deviceLockScreenControl")
            } header: {
                Text("Input Authorization")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if controller.anySessionHasEffectiveInput {
                        Text("Can't promote to Always Allow Requests or turn Lock Screen Control back on while a device currently controls this Mac. Never bypasses the Allow Input master switch on the Input page.")
                    } else {
                        Text("This is a request policy, not a live toggle: even Always Allow Requests still requires the device to explicitly ask each session, and never bypasses the Allow Input master switch on the Input page.")
                    }
                    Text("Lock Screen Control: a device you trust with control can also show this Mac's own lock screen while it's locked, so you can type your password there and macOS unlocks. On with Always Allow Requests; with Ask, only if control was allowed before the Mac locked; never with Never Allow or with Allow Input off. Turn it off to keep this device to the unlocked desktop. Only typing, Return, Delete and clicks reach the lock screen. Keys go straight to macOS: MeowDisplay doesn't check, log or keep your password.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if isPaired {
                Section("Display Arrangement") {
                    Picker("Display Arrangement", selection: Binding(
                        get: { controller.alwaysAllowsDisplayArrangement(peerID: peerID) },
                        set: { controller.setAlwaysAllowDisplayArrangement($0, peerID: peerID) })) {
                        Text("Ask Every Time").tag(false)
                        Text("Always Allow Display Arrangement for This Paired Device").tag(true)
                    }
                    .disabled(controller.anySessionHasEffectiveInput && !controller.alwaysAllowsDisplayArrangement(peerID: peerID))
                }
            }

            filesSection
            clipboardSection

            networkTransportSection

            Section {
                Picker("Connection Requests", selection: Binding(
                    get: { controller.sessionPolicy(peerID: peerID) },
                    set: { controller.setSessionPolicy($0, peerID: peerID) })) {
                    Text("Default").tag(IncomingSessionPeerPolicy?.none)
                    Text("Always Allow").tag(IncomingSessionPeerPolicy?.some(.alwaysAllow))
                    Text("Block").tag(IncomingSessionPeerPolicy?.some(.blocked))
                }
            } header: {
                Text("Connections")
            } footer: {
                Text("Default follows Automatically Allow Connections on the Devices page. Blocking keeps the device paired. Neither choice allows input.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Forget Device…", role: .destructive) {
                    controller.requestForget(peerID: peerID, name: name)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(name)
        // Forgotten while open: return to the Devices page.
        .onChange(of: isPaired) { _, paired in
            if !paired { dismiss() }
        }
    }

    /// Remote Finder for this device: how long (Ask each session / Always / Block), where
    /// (approved folders / all accessible files) and what (browse, download, upload, modify,
    /// delete). Widening is refused while any device controls this Mac; narrowing and Revoke
    /// always work and apply to a live session at its next request (Revoke: at once).
    @ViewBuilder
    private var filesSection: some View {
        let policy = FilesDevicePolicyStore.policy(peerID: peerID)
        let locked = controller.anySessionHasEffectiveInput
        let session = controller.sessions.first { $0.deviceID == peerID && $0.applicationAuthenticated }
        Section {
            Picker("Access", selection: Binding(
                get: { policy.access },
                set: { var p = policy; p.access = $0; controller.setFilesPolicy(p, peerID: peerID) })) {
                Text("Ask Every Session").tag(FilesAccess.ask)
                Text("Always Allow").tag(FilesAccess.always)
                Text("Block").tag(FilesAccess.block)
            }
            if policy.access == .always {
                Picker("Reaches", selection: Binding(
                    get: { policy.scope },
                    set: { var p = policy; p.scope = $0; controller.setFilesPolicy(p, peerID: peerID) })) {
                    Text("Approved Folders").tag(FilesScope.selectedFolders)
                    Text("All Accessible Files").tag(FilesScope.allAccessible)
                }
                ForEach(FilesCapability.allCases, id: \.self) { c in
                    Toggle(Self.capabilityTitle(c), isOn: Binding(
                        get: { policy.capabilities.contains(c) },
                        set: { on in
                            var p = policy
                            if on { p.capabilities.insert(c) } else { p.capabilities.remove(c) }
                            if !p.capabilities.contains(.browse) { p.capabilities = [] }   // nothing works without browsing
                            controller.setFilesPolicy(p, peerID: peerID)
                        }))
                    .disabled(locked && !policy.capabilities.contains(c))
                }
                Toggle("Show Hidden Files", isOn: Binding(
                    get: { policy.showHidden },
                    set: { var p = policy; p.showHidden = $0; controller.setFilesPolicy(p, peerID: peerID) }))
                    .disabled(locked && !policy.showHidden)
            }
            if let session, session.filesAllowedEpoch != nil || policy.access == .always {
                Button("Revoke Files Access Now", role: .destructive) { controller.revokeFilesAccess(peerID: peerID) }
            }
        } header: {
            Text("Files")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if locked {
                    Text("Files access can't be widened while a device controls this Mac. Narrowing and Revoke always work.")
                }
                Text(policy.scope == .allAccessible && policy.access == .always
                     ? "All Accessible Files: the home folder and connected drives, only where macOS lets MeowDisplay read (it may ask you first). Never ~/Library, other users' files or protected locations."
                     : "Approved folders are chosen in Settings ▸ Displays. Replaced and deleted items go to the Trash. Files access never gives control of this Mac, and control never gives Files access.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Unified Clipboard for this device: Ask each session / Always / Block, and which way.
    /// Independent of Files and of control.
    @ViewBuilder
    private var clipboardSection: some View {
        let hub = ClipboardHub.shared
        let policy = hub.policy(peerID: peerID)
        let locked = controller.anySessionHasEffectiveInput
        Section {
            Picker("Access", selection: Binding(
                get: { policy.access },
                set: { var p = policy; p.access = $0; hub.setPolicy(p, peerID: peerID); controller.objectWillChange.send() })) {
                Text("Ask Every Session").tag(ClipboardAccess.ask)
                Text("Always Allow").tag(ClipboardAccess.always)
                Text("Block").tag(ClipboardAccess.block)
            }
            Picker("Direction", selection: Binding(
                get: { policy.direction },
                set: { var p = policy; p.direction = $0; hub.setPolicy(p, peerID: peerID); controller.objectWillChange.send() })) {
                Text("Both Ways").tag(ClipDirection.both)
                Text("Mac to Device Only").tag(ClipDirection.toDevice)
                Text("Device to Mac Only").tag(ClipDirection.toMac)
            }
            .disabled(policy.access == .block)
            Button("Revoke Clipboard Access Now", role: .destructive) { hub.revoke(peerID: peerID) }
        } header: {
            Text("Clipboard")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if locked { Text("Clipboard access can't be widened while a device controls this Mac. Narrowing and Revoke always work.") }
                Text("Works only while Unified Clipboard is on in Settings ▸ Clipboard and the device turned it on too. Clipboard access never gives control of this Mac or access to its files.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    static func capabilityTitle(_ c: FilesCapability) -> String {
        switch c {
        case .browse: return String(localized: "Browse and Preview")
        case .download: return String(localized: "Save to Device and Share")
        case .upload: return String(localized: "Upload and New Folders")
        case .modify: return String(localized: "Rename, Move, Copy, Compress")
        case .delete: return String(localized: "Move to Trash")
        }
    }

    /// Per-device TCP/QUIC choice (the Mac is the only selection authority).
    /// QUIC is offered only once this device has shown it supports it; Auto
    /// then uses TCP until it does. USB ignores this setting.
    @ViewBuilder
    private var networkTransportSection: some View {
        let quicSelectable = controller.quicSelectable(peerID: peerID)
        let preference = controller.networkTransportPreference(peerID: peerID)
        let options = NetworkTransportPreference.allCases.filter {
            $0 != .quic || quicSelectable || preference == .quic
        }
        Section {
            Picker("Network Transport", selection: Binding(
                get: { controller.networkTransportPreference(peerID: peerID) },
                set: { controller.setNetworkTransportPreference($0, peerID: peerID) })) {
                ForEach(options) { option in
                    Text(option.title).tag(option)
                }
            }
            if let session, let route = session.routeLabel {
                LabeledContent("Currently", value: session.networkProtocol.map { "\($0.title) · \(route)" }
                    ?? route)
            }
        } header: {
            Text("Network")
        } footer: {
            Text(quicSelectable
                 ? "Auto uses QUIC when this device supports it and uses TCP if QUIC can't reach it. Both use the same pairing and encryption. USB is unaffected."
                 : "QUIC isn't available for this device yet, so Auto uses TCP. It becomes available after a connection with a MeowDisplay version that supports it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// This device's own Mirror/Extend mode and Mirror source (issue #20).
    /// Mac-authoritative and Mac-local like Extend shape; changing it
    /// rebuilds this device's stream only — other connected devices keep
    /// running untouched.
    @ViewBuilder
    private func displayModeSection(_ session: DeviceSession) -> some View {
        let preference = controller.displayModePreference(for: session)
        Section {
            Picker("Mode", selection: Binding(
                get: { DeviceModeChoice(preference.mode) },
                set: { choice in
                    if let mode = choice.mode {
                        controller.requestMode(mode, for: session)
                    } else {
                        controller.followDefaultMode(for: session)
                    }
                })) {
                Text("Mac Default (\(controller.mode.title))",
                     comment: "Per-device display mode option: follow the Mac's default mode, named in parentheses.")
                    .tag(DeviceModeChoice.macDefault)
                Text("Extend", comment: "Display mode: add the device as a second, separate screen (not the verb \"to extend\").")
                    .tag(DeviceModeChoice.extend)
                    .disabled(!controller.videoEnabled)
                Text("Mirror", comment: "Display mode: duplicate the Mac's screen onto the device.")
                    .tag(DeviceModeChoice.mirror)
                    .disabled(!controller.hasUsablePhysicalDisplay)
                if preference.mode == .window {
                    // Chosen on the device, which picks the windows; shown so
                    // the picker reflects it. Switching away is always allowed.
                    Text("Windows", comment: "Display mode: selected Mac windows, chosen on the device.")
                        .tag(DeviceModeChoice.window)
                }
            }
            if session.displayAssignment.mode == .mirror {
                DeviceMirrorSourcePicker(
                    choice: preference.mirrorSource,
                    defaultUUID: controller.mirrorDisplayUUID,
                    onChange: { controller.requestMirrorSource($0, for: session) })
            }
            LabeledContent("Currently", value: session.displayAssignment.summary)
            if let notice = session.displayModeNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Display Mode")
        } footer: {
            Text("Only affects this device. Changing it restarts this device's stream; other connected devices keep running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// This device's own Extend shape (PROTOCOL.md 6.7) — Mac-authoritative,
    /// unlike the receiver-reported sections below: `session.sender` is the
    /// live source of truth and this control writes straight through it via
    /// `requestExtendShape`, the same path a receiver's own
    /// `extendShapeRequest` takes.
    @ViewBuilder
    private func extendShapeSection(_ session: DeviceSession) -> some View {
        Section {
            Picker("Extend Display", selection: Binding(
                get: { session.extendShapePreference.shape },
                set: { shape in
                    var preference = session.extendShapePreference
                    preference.shape = shape
                    session.sender.requestExtendShape(preference)
                })) {
                ForEach(ExtendDisplayShape.allCases) { shape in
                    Text(shape.title).tag(shape)
                }
            }
            if session.extendShapePreference.shape == .automatic {
                Toggle("Use Full Display", isOn: Binding(
                    get: { session.extendShapePreference.useFullDisplay },
                    set: { value in
                        var preference = session.extendShapePreference
                        preference.useFullDisplay = value
                        session.sender.requestExtendShape(preference)
                    }))
            }
            Picker("Display Scaling", selection: Binding(
                get: { session.extendShapePreference.desktopSize },
                set: { size in
                    var preference = session.extendShapePreference
                    preference.desktopSize = size
                    session.sender.requestExtendShape(preference)
                })) {
                ForEach(ExtendDesktopSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
        } header: {
            Text("Extend Shape")
        } footer: {
            Text("Only affects this device. Takes effect immediately while Extend is active. Display Scaling makes text and controls larger; macOS System Settings can't change this display's resolution, so MeowDisplay manages it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// This device's own receiver-enforced max-FPS preference (PART 2/3/4) —
    /// same Mac-authoritative, `session.sender`-backed pattern as
    /// `extendShapeSection` above, writing through `requestMaxFPS`. The
    /// picker only ever offers tiers this device can currently actually
    /// reach (PART 2): filtered by the receiver's own advertised refresh
    /// rate AND the encoder-safe ceiling for the stream's current encode
    /// size, computed locally via `EncoderCapability` — the Mac already
    /// knows its own encode dimensions, no round trip needed.
    @ViewBuilder
    private func maxFPSSection(_ session: DeviceSession) -> some View {
        let hasLiveSize = session.videoWidth > 0 && session.videoHeight > 0
        let encoderSafeFPS = hasLiveSize
            ? EncoderCapability.codecSafeFPS(width: session.videoWidth, height: session.videoHeight)
            : EncoderCapability.supportedFPSTiers.last ?? StreamingFPSPolicy.hardCapFPS
        let availableTiers = StreamingFPSPolicy.availableUserCeilingTiers(
            receiverMaxFPS: session.receiverMaxFPS, encoderSafeFPS: encoderSafeFPS)
        Section {
            Toggle("Enforce Maximum FPS", isOn: Binding(
                get: { session.maxFPSPreference.enabled },
                set: { enabled in
                    var preference = session.maxFPSPreference
                    preference.enabled = enabled
                    session.sender.requestMaxFPS(preference)
                }))
            if session.maxFPSPreference.enabled {
                // A stored ceiling the filter now hides (120 on a 60 Hz
                // device) shows as the tier that actually applies.
                Picker("Maximum FPS", selection: Binding(
                    get: { MaxFPSPicker.selection(session.maxFPSPreference, among: availableTiers) },
                    set: { fps in
                        var preference = session.maxFPSPreference
                        preference.maxFPS = fps
                        session.sender.requestMaxFPS(preference)
                    })) {
                    ForEach(availableTiers, id: \.self) { fps in
                        Text("\(fps)").tag(fps)
                    }
                }
            }
        } header: {
            Text("Maximum FPS")
        } footer: {
            if hasLiveSize {
                Text(fpsLimitationText(width: session.videoWidth, height: session.videoHeight,
                                       encoderSafeFPS: encoderSafeFPS))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Only affects this device. Unavailable values (above this device's own refresh rate, or above what the current display size can safely encode) are hidden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// PART 5 exact user-facing text: derived from the CURRENT final encode
    /// dimensions, never hardcoded from aspect ratio alone — a smaller 16:9
    /// stream that genuinely supports 120 says so, and stays quiet unless
    /// something is actually limiting it below what was requested.
    private func fpsLimitationText(width: Int, height: Int, encoderSafeFPS: Int) -> String {
        guard let profile = StreamingProfile(rawValue: UserDefaults.standard.string(forKey: "streamingProfile") ?? "") else {
            return String(localized: "Maximum for this display size: \(encoderSafeFPS) FPS.")
        }
        let requested = StreamingFPSPolicy.profileRequestedFPS(profile: profile, requestedFPS: nil)
        if encoderSafeFPS >= requested {
            return String(localized: "Maximum for this display size: \(encoderSafeFPS) FPS.")
        }
        return String(localized: "\(profile.label) requests \(requested) FPS. Limited to \(encoderSafeFPS) FPS at this display size.",
                      comment: "The first value is a streaming profile name, such as Performance.")
    }

    @ViewBuilder
    private func receiverControlsSection(_ session: DeviceSession) -> some View {
        Section("Receiver Controls") {
            Picker("Input Mode", selection: Binding(
                get: { session.receiverInputMode },
                set: { value in
                    session.receiverInputMode = value
                    session.sender.setReceiverControlOverrides(inputMode: value)
                })) {
                Text("Direct").tag("direct")
                Text("Trackpad", comment: "Input mode: relative pointer control like a laptop trackpad, not the physical accessory.").tag("trackpad")
            }
            .pickerStyle(.segmented)

            if session.receiverInputMode == "trackpad" {
                VStack(alignment: .leading) {
                    Slider(value: Binding(
                        get: { session.receiverTrackpadSensitivity },
                        set: { value in
                            session.receiverTrackpadSensitivity = value
                            session.sender.setReceiverControlOverrides(trackpadSensitivity: value)
                        }), in: 0.5...2.0)
                    Text("Sensitivity: \(session.receiverTrackpadSensitivity, specifier: "%.1f")×")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("Haptics", isOn: Binding(
                get: { session.receiverHapticsEnabled },
                set: { value in
                    session.receiverHapticsEnabled = value
                    session.sender.setReceiverControlOverrides(hapticsEnabled: value)
                }))

            Toggle("Avoid Notch", isOn: Binding(
                get: { session.receiverAvoidNotch },
                set: { value in
                    session.receiverAvoidNotch = value
                    session.sender.setReceiverControlOverrides(avoidNotch: value)
                }))

            Picker("Pinch Gesture", selection: Binding(
                get: { session.receiverPinchTarget },
                set: { value in
                    session.receiverPinchTarget = value
                    session.sender.setReceiverControlOverrides(pinchTarget: value)
                })) {
                Text("Viewport").tag("viewport")
                Text("App").tag("app")
                Text("Disabled").tag("disabled")
            }
            Picker("Rotate Gesture", selection: Binding(
                get: { session.receiverRotateTarget },
                set: { value in
                    session.receiverRotateTarget = value
                    session.sender.setReceiverControlOverrides(rotateTarget: value)
                })) {
                Text("Viewport").tag("viewport")
                Text("App").tag("app")
                Text("Disabled").tag("disabled")
            }
            Toggle("Snap Rotation", isOn: Binding(
                get: { session.receiverSnapRotation },
                set: { value in
                    session.receiverSnapRotation = value
                    session.sender.setReceiverControlOverrides(snapRotation: value)
                }))
        }
    }

    /// Shown once, whenever EITHER Pinch or Rotate is App — never duplicated
    /// when both are — and reuses the exact same canonical model
    /// (`AppGestureCommands`/`AppGestureCommandKind`/`KeyboardShortcut`/
    /// `ModifierChord`/`appGestureCommandEditableKeys`) as iOS's
    /// Experimental App Gesture Commands editor. There is no Mac-local
    /// storage for these values: every edit here is pushed straight to the
    /// connected receiver via `setReceiverControlOverrides`, which is also
    /// the authoritative store — this section only reflects what the
    /// receiver last reported (`session.receiverAppGestureCommands`).
    @ViewBuilder
    private func appGestureCommandsSection(_ session: DeviceSession) -> some View {
        Section {
            Text("Experimental")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            Text("Some Mac apps use different shortcuts for zooming and rotating. Customize the commands sent to this device when App mode is selected.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(AppGestureCommandKind.allCases) { kind in
                appGestureCommandRow(session, kind: kind)
            }
        } header: {
            Text("App Gesture Commands")
        }
    }

    @ViewBuilder
    private func appGestureCommandRow(_ session: DeviceSession, kind: AppGestureCommandKind) -> some View {
        let shortcut = session.receiverAppGestureCommands.shortcut(for: kind)
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(kind.title, value: appGestureCommandDisplayText(for: shortcut))
            HStack {
                ForEach(ControlModifier.allCases) { modifier in
                    Toggle(modifier.symbol, isOn: Binding(
                        get: { shortcut.modifiers.contains(modifier) },
                        set: { enabled in
                            var updated = session.receiverAppGestureCommands
                            var current = updated.shortcut(for: kind)
                            var values = current.modifiers.modifiers
                            if enabled { values.insert(modifier) } else { values.remove(modifier) }
                            current.modifiers = ModifierChord(values)
                            updated.setShortcut(current, for: kind)
                            session.receiverAppGestureCommands = updated
                            session.sender.setReceiverControlOverrides(appGestureCommands: updated)
                        }))
                    .toggleStyle(.button)
                }
                Picker("Key", selection: Binding(
                    get: { shortcut.usage },
                    set: { usage in
                        var updated = session.receiverAppGestureCommands
                        var current = updated.shortcut(for: kind)
                        current.usage = usage
                        updated.setShortcut(current, for: kind)
                        session.receiverAppGestureCommands = updated
                        session.sender.setReceiverControlOverrides(appGestureCommands: updated)
                    })) {
                    ForEach(appGestureCommandEditableKeys, id: \.1) { Text($0.0).tag($0.1) }
                }
                .labelsHidden()
                .frame(width: 90)
            }
        }
    }

    @ViewBuilder
    private func audioSyncSection(_ session: DeviceSession, entry: SenderController.ActiveDisplayEntry?) -> some View {
        Section("Audio & Sync") {
            LabeledContent("Audio", value: (entry?.audioActive ?? false) ? "On" : "Off")
            LabeledContent("A/V Sync", value: "\(session.receiverAVSyncOffsetMs >= 0 ? "+" : "")\(session.receiverAVSyncOffsetMs) ms")
            Text("A/V Sync is set on the receiver — this Mac can only display it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func functionTraySection(_ session: DeviceSession) -> some View {
        Section("Function Tray") {
            Toggle("Function Tray", isOn: Binding(
                get: { session.receiverFunctionTrayEnabled },
                set: { value in
                    session.receiverFunctionTrayEnabled = value
                    session.sender.setReceiverControlOverrides(functionTrayEnabled: value)
                }))
            Toggle("Keyboard Button", isOn: Binding(
                get: { session.receiverKeyboardButtonEnabled },
                set: { value in
                    session.receiverKeyboardButtonEnabled = value
                    session.sender.setReceiverUIPreferences(
                        trayEnabled: session.receiverTrayEnabled, keyboardButtonEnabled: value)
                }))
            Toggle("Control Tray", isOn: Binding(
                get: { session.receiverTrayEnabled },
                set: { value in
                    session.receiverTrayEnabled = value
                    session.sender.setReceiverUIPreferences(
                        trayEnabled: value, keyboardButtonEnabled: session.receiverKeyboardButtonEnabled)
                }))
            Text("Tray item layout is configured on the device.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The per-device Mode picker's three choices.
private enum DeviceModeChoice: Hashable {
    case macDefault
    case extend
    case mirror
    case window

    init(_ mode: CaptureMode?) {
        switch mode {
        case nil: self = .macDefault
        case .extend: self = .extend
        case .mirror: self = .mirror
        case .window: self = .window
        }
    }

    var mode: CaptureMode? {
        switch self {
        case .macDefault: return nil
        case .extend: return .extend
        case .mirror: return .mirror
        case .window: return .window
        }
    }
}

/// This device's own Mirror source: the Mac's default source, Automatic,
/// or a specific display — including another device's extended desktop.
private struct DeviceMirrorSourcePicker: View {
    let choice: MirrorSourcePreference?
    let defaultUUID: String?
    let onChange: (MirrorSourcePreference?) -> Void
    @State private var candidates: [MirrorDisplayCandidate] = []
    @State private var loaded = false

    private static let macDefaultTag = "\u{0}default"
    private static let automaticTag = "\u{0}automatic"

    private var tag: String {
        switch choice {
        case nil: return Self.macDefaultTag
        case .automatic: return Self.automaticTag
        case .display(let uuid): return uuid
        }
    }

    /// The display this device would mirror if it isn't using Automatic.
    private var explicitUUID: String? { choice.map(\.displayUUID) ?? defaultUUID }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Mirror Display", selection: Binding(
                // A remembered display that is disconnected has no tag; it
                // shows as Automatic, which is what capture uses meanwhile.
                // The stored choice is kept.
                get: {
                    PickerSelection.valid(tag, among: [Self.macDefaultTag, Self.automaticTag]
                        + candidates.compactMap(\.persistentID), fallback: Self.automaticTag)
                },
                set: { value in
                    switch value {
                    case Self.macDefaultTag: onChange(nil)
                    case Self.automaticTag: onChange(.automatic)
                    default: onChange(.display(uuid: value))
                    }
                })) {
                Text("Mac Default").tag(Self.macDefaultTag)
                Text("Automatic").tag(Self.automaticTag)
                ForEach(candidates) { candidate in
                    Text(candidate.label)
                        .tag(candidate.persistentID ?? "")
                        .disabled(candidate.persistentID == nil)
                }
            }
            if let explicitUUID, loaded, !candidates.contains(where: { $0.persistentID == explicitUUID }) {
                Text("Selected display isn't currently available — using Automatic until it reconnects.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .task {
            candidates = await MirrorDisplayCandidate.listCandidates()
            loaded = true
        }
    }
}
