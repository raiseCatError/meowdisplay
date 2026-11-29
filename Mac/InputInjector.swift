import CoreGraphics
import AppKit
import Darwin

/// System double-click thresholds. Interval is public API; distance is read from
/// AppKit's `NSDoubleClickDistance()` (same value the Window Server uses).
private enum SystemClickMetrics {
    static var interval: TimeInterval { NSEvent.doubleClickInterval }

    static var distance: CGFloat {
        doubleClickDistanceFn?() ?? 4
    }

    private typealias DoubleClickDistanceFn = @convention(c) () -> CGFloat
    private static let doubleClickDistanceFn: DoubleClickDistanceFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_LAZY),
              let sym = dlsym(handle, "NSDoubleClickDistance") else { return nil }
        return unsafeBitCast(sym, to: DoubleClickDistanceFn.self)
    }()
}

/// Where `InputInjector`'s synthetic events go. The app always posts to the
/// HID event tap; tests record them instead, so grant and revocation paths
/// can be checked end to end without moving the real pointer or typing.
protocol SyntheticEventSink: Sendable {
    func post(_ event: CGEvent)
}

struct HIDEventTapSink: SyntheticEventSink {
    func post(_ event: CGEvent) {
        // While the Privacy Shield asks for the login password, only this Mac's own input counts;
        // releases still go out so nothing a device held stays stuck down.
        guard !PrivacyShieldWindows.isUnlocking || PrivacyShieldPolicy.postsWhileUnlocking(event.type, flags: event.flags) else { return }
        event.post(tap: .cghidEventTap)
    }
}

/// Turns normalized touch coordinates from the phone into mouse events on a
/// target display. Touch semantics: finger down = left button down, finger
/// move = drag, finger up = button up — i.e. the phone acts as a touchscreen.
final class InputInjector {

    /// The lock state input waits on (tests set their own; the app keeps `.shared` current).
    var privacyGate: MacPrivacyGate = .shared
    /// On while this connection's receiver shows the Mac's lock screen (`MacSender`): then, while
    /// locked, only what the login window needs gets in (`LockScreenInputFilter`), and only input
    /// `MacSender` hands over as that view's own (`perform(for:_:)`).
    var lockScreenGate: LockScreenInputGate?
    /// The episode the event being handled was made in (`perform(for:_:)`); the desktop unless
    /// `MacSender` says otherwise. Under `inputLock`.
    private var eventEpisode: InputEpisode = .desktop
    /// The episode whatever is held now (keys, modifiers, buttons, the pen) was pressed in. Under
    /// `inputLock`. Nil: nothing allowed since the last release of everything.
    private var heldEpisode: InputEpisode?
    private let eventSink: SyntheticEventSink
    private let displayID: CGDirectDisplayID
    // This session's ephemeral input grant (per-device-session milestone) —
    // shared with the owning `MacSender`'s own control-message-level gate so
    // both read the exact same bit under the same lock. See
    // `SessionInputGrantBox`'s doc comment for why a plain shared `Bool`
    // isn't safe here.
    private let sessionInputGrant: SessionInputGrantBox
    // Preference changes arrive on the main actor; receiver messages arrive on
    // Network's callback queue. Serialize them so cancellation cannot race a
    // new synthetic down event.
    private let inputLock = NSRecursiveLock()
    private var isDown = false
    private var penDown = false
    // M7 pointer/click wire (pv 5): which synthetic mouse button, if any,
    // `PointerGestureEngine` currently holds down, plus the click count its
    // `mouseDown` carried — every subsequent move/drag/up event echoes that
    // same clickState, matching the CGEvent convention AppKit/WebKit expect
    // across one press.
    private var pointerHeldButton: CGMouseButton?
    private var pointerHeldOnDesktop = false
    private var pointerHeldClickCount: Int64 = 1
    // A real event source (vs nil) plus non-zero clickState on down/up: menu
    // tracking treats sourceless/zero-click synthetic clicks as malformed — menus
    // open but their tracking session breaks, leaving zombie menu windows
    // composited on the display (visible in the stream, unclickable).
    private let source = CGEventSource(stateID: .hidSystemState)
    // Synthetic OpenDisplay tablet — conspicuous in logs; not Wacom (0x056A) or
    // typical small driver IDs (1, 2, …).
    private let tabletVendorID: Int64 = 0x0D15       // "ODIS"
    private let tabletProductID: Int64 = 0x0101
    private let deviceID: Int64 = 424242
    private let pointerID: Int64 = 0x0D02              // pen tip
    private let vendorPointerType: Int64 = 0x0802    // Grip Pen (what apps expect)
    private let capabilityMask: Int64 = 0x05C7       // pressure + tilt + rotation + buttons
    private var inRange = false

    // Pencil-only synthetic click counting — tablet events don't get click
    // state from the Window Server, so we mirror macOS double-click prefs here.
    private struct PenClickSession {
        let downLocation: CGPoint
        let clickState: Int
    }

    private struct PenCompletedClick {
        let upTime: CFAbsoluteTime
        let downLocation: CGPoint
        let clickState: Int
    }

    private var penClickSession: PenClickSession?
    private var penLastClick: PenCompletedClick?

    // Hardware keys currently held down (M4) — released on cancellation so a
    // dropped session can never leave a modifier or arrow key stuck.
    private var heldKeys = HeldKeyTracker()
    private var scrollRemainder = ScrollRemainder()
    private var heldModifiers = HeldModifierTracker()

    // Window mode: maps canvas points to the right Mac window, or to
    // nothing. Nil for Mirror/Extend, where the canvas is one display.
    private var targetMapper: InputTargetMapper?
    // A mapped point for the tablet path, which positions by `screenPoint`.
    private var mappedOverride: CGPoint?
    // Mirror/Extend: where pointer input starts while the Mac cursor is on another display
    // (`DisplayReentryPoint`). Per injector, so per session and target display.
    private var reentry = DisplayReentryPoint()
    /// Tests only: where the Mac cursor is. Nil: the real cursor.
    var cursorLocator: (() -> CGPoint)?
    var desktopDisplayBounds: ((CGPoint) -> CGRect?)?

    /// Install or remove the window-workspace mapper. Held input is released
    /// first: nothing pressed under one mapping is released under another.
    func setTargetMapper(_ mapper: InputTargetMapper?) {
        inputLock.lock()
        defer { inputLock.unlock() }
        cancelActiveInputLocked()
        targetMapper = mapper
    }

    /// Window mode keyboard gate: keys only reach the active tile's window.
    private func keyboardTargetReady() -> Bool {
        targetMapper?.keyboardTargetReady() ?? true
    }

    init(displayID: CGDirectDisplayID, sessionInputGrant: SessionInputGrantBox,
         eventSink: SyntheticEventSink = HIDEventTapSink()) {
        self.displayID = displayID
        self.sessionInputGrant = sessionInputGrant
        self.eventSink = eventSink
    }

    /// Runs `body` (one or more `handle…` calls) as input made in `episode`: it acts only while the
    /// Mac is in that episode (the unlocked desktop, or that lock screen view live). Checked under
    /// the input lock, so an unlock or a new view landing between `MacSender`'s own check and the
    /// post can't turn input meant for one into input for the other.
    func perform(for episode: InputEpisode, _ body: () -> Void) {
        inputLock.lock()
        defer { inputLock.unlock() }
        let outer = eventEpisode
        eventEpisode = episode
        defer { eventEpisode = outer }
        body()
    }

    /// Release every synthetic contact when capture is paused, torn down,
    /// or input is disabled while a gesture is active.
    func cancelActiveInput() {
        inputLock.lock()
        defer { inputLock.unlock() }
        cancelActiveInputLocked()
    }

    /// Caller must already hold inputLock.
    private func cancelActiveInputLocked() {
        let point = currentCursor()
        scrollRemainder.reset()
        // Window mode: the release of a cancelled drag never arrives, so its binding ends here.
        targetMapper?.cancelBinding()

        if isDown {
            if let event = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseUp,
                mouseCursorPosition: point,
                mouseButton: .left
            ) {
                event.setIntegerValueField(.mouseEventClickState, value: 0)
                eventSink.post(event)
            }
            isDown = false
        }

        // M7: release whichever pointer-engine button (left or right) is
        // currently held. This is the stuck-button safety net for the
        // absolute/precision/chord pointer model — it MUST run on
        // disconnect, input-disable, pause, and gesture-ownership takeover,
        // exactly like the legacy touch `isDown` release above.
        if let button = pointerHeldButton {
            let type: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp
            if let event = CGEvent(mouseEventSource: source, mouseType: type,
                                   mouseCursorPosition: point, mouseButton: button) {
                event.setIntegerValueField(.mouseEventClickState, value: pointerHeldClickCount)
                eventSink.post(event)
                pointerHeldButton = nil
                pointerHeldOnDesktop = false
            }
        }

        if penDown {
            penClickSession = nil
            postTabletPoint(
                phase: .up,
                x: nil,
                y: nil,
                pressure: 0,
                tiltX: 0,
                tiltY: 0,
                rotation: 0,
                cancelClick: true
            )
            penDown = false
        }

        if inRange {
            setProximity(entering: false, at: point)
        }

        penClickSession = nil
        penLastClick = nil

        // A key sent with exact modifiers goes up with the flags it went down
        // with, never the held ones it was kept apart from.
        let exactFlags = heldKeys.exactFlags
        for usage in heldKeys.releaseAll() {
            postKeyEvent(keyCode: usage.keyCode, keyDown: false, flags: exactFlags[usage] ?? heldModifiers.flags)
        }
        for modifier in heldModifiers.releaseAll() {
            postKeyEvent(keyCode: modifier.keyCode, keyDown: false, flags: heldModifiers.flags)
        }
        heldEpisode = nil
    }

    static func ensureAccessibilityPermission() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            Log.info("Accessibility permission missing — prompt requested")
        }
        return trusted
    }

    /// x/y are normalized [0,1] in video space (origin top-left).
    func handleTouch(phase: String, x: Double, y: Double) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.touch) else { return }
        let point: CGPoint
        if let mapper = targetMapper {
            let mapPhase: InputMapPhase = phase == "began" ? .down : (phase == "moved" ? (isDown ? .drag : .hover) : .up)
            if let mapped = mapper.mapPointer(phase: mapPhase, x: x, y: y, dx: 0, dy: 0) {
                point = mapped
            } else if mapPhase == .up, isDown {
                point = currentCursor()   // always release what was pressed
            } else {
                return
            }
        } else {
            let g = displayGeometry()   // global CG coords, y-down
            point = InputCoordinateMapper.point(x: x, y: y, in: g.bounds, pixelScale: g.scale)
        }

        let type: CGEventType
        // Click count on the release. A cancel means "a second finger joined,
        // this was a scroll, not a tap" — but there is no CGEvent for undoing a
        // press, and a plain up over the press point is indistinguishable from a
        // click, so every two-finger scroll opened whatever was under finger one.
        // Releasing with clickCount 0 keeps the button state honest while telling
        // AppKit and WebKit not to synthesize a click. Only the cancel path gets
        // 0: a zero-click *down* is what breaks menu tracking (see above).
        var clickState = 1
        switch phase {
        case "began":
            type = .leftMouseDown
            isDown = true
        case "moved":
            type = isDown ? .leftMouseDragged : .mouseMoved
        case "ended":
            guard isDown else { return }   // spurious up without a down
            type = .leftMouseUp
            isDown = false
        case "cancelled":
            guard isDown else { return }
            type = .leftMouseUp
            isDown = false
            clickState = 0
        default:
            return
        }

        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        // See `MouseEventFlags`'s doc: never let a touch tap silently
        // inherit ambient/global modifier state left over from some other
        // synthetic event (e.g. a system-gesture keyboard shortcut) —
        // always state explicitly what this click intentionally carries.
        event.flags = heldModifiers.flags
        eventSink.post(event)
    }

    /// dx/dy in display pixels, natural-scrolling sign from the phone.
    /// Scroll events take points, so convert via the display's pixel scale.
    func handleScroll(dx: Double, dy: Double, desktopTrackpad: Bool = false, atCurrentCursor: Bool = false) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed() else { return }
        let whole: (dx: Int32, dy: Int32)
        if atCurrentCursor {
            // Edge-strip deltas are receiver points. The event uses the actual
            // pointer position even in Window mode and never moves the pointer.
            whole = scrollRemainder.take(dxPoints: dx, dyPoints: dy)
        } else if desktopTrackpad {
            let g = displayGeometry()
            whole = scrollRemainder.take(dxPoints: dx / g.scale, dyPoints: dy / g.scale)
        } else if let mapper = targetMapper {
            // The tile under the workspace pointer, only where its window is
            // frontmost; the Mac pointer moves onto it first (no focus change).
            guard let p = mapper.mapPointer(phase: .scroll, x: nil, y: nil, dx: 0, dy: 0) else { return }
            let here = currentCursor()
            if pointerHeldButton == nil, !isDown, abs(here.x - p.x) > 1 || abs(here.y - p.y) > 1,
               let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) {
                move.flags = heldModifiers.flags
                eventSink.post(move)
            }
            let v = mapper.scrollVector(dx: dx, dy: dy)
            whole = scrollRemainder.take(dxPoints: v.dx, dyPoints: v.dy)
        } else {
            let g = displayGeometry()
            // Scroll the receiver's display, never the one the cursor was left on.
            guard let start = reentry.origin(cursor: currentCursor(), in: g.bounds, pixelScale: g.scale) else { return }
            if !start.cursorOnDisplay {
                guard pointerHeldButton == nil, !isDown else { return }
                postMouseMoved(to: start.point)
            }
            whole = scrollRemainder.take(dxPoints: dx / g.scale, dyPoints: dy / g.scale)
        }
        guard whole.dx != 0 || whole.dy != 0 else { return }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 2,
                                  wheel1: whole.dy,
                                  wheel2: whole.dx,
                                  wheel3: 0) else { return }
        if atCurrentCursor { event.location = currentCursor() }
        event.flags = heldModifiers.flags   // see `MouseEventFlags`'s doc
        eventSink.post(event)
    }

    // MARK: - Pointer / click gestures (M7)

    /// Absolute cursor move (`PointerCommand.moveAbsolute`). Never implies a
    /// button — if the engine already holds one down (a left/right drag in
    /// progress), the event type reflects that automatically so the drag
    /// keeps moving; otherwise it's a plain `mouseMoved`.
    func handlePointerMove(x: Double, y: Double) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.pointerMove) else { return }
        if let mapper = targetMapper {
            guard let point = mapper.mapPointer(phase: pointerHeldButton == nil ? .hover : .drag, x: x, y: y, dx: 0, dy: 0) else { return }
            postPointerMotion(to: point)
            return
        }
        let g = displayGeometry()
        let point = InputCoordinateMapper.point(x: x, y: y, in: g.bounds, pixelScale: g.scale)
        reentry.note(point, in: g.bounds)
        postPointerMotion(to: point)
    }

    /// Native Trackpad motion uses desktop points. Legacy relative input and a
    /// confined Trackpad use the selected display's re-entry point.
    /// `followsView`: a Window-mode pane's view may follow this move (Auto-Pan); by default only
    /// Trackpad points do (`WorkspaceAutoPanWire.followsView`).
    func handlePointerMoveRelative(dx: Double, dy: Double, trackpadPoints: Bool = false, desktopTrackpad: Bool = false,
                                   followsView: Bool? = nil) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.pointerMove) else { return }
        guard dx.isFinite, dy.isFinite else { return }
        if desktopTrackpad {
            guard let point = InputCoordinateMapper.desktopRelativePoint(
                from: currentCursor(), dx: dx, dy: dy, displayAt: desktopDisplayBounds ?? Self.activeDisplayBounds
            ) else { return }
            postPointerMotion(to: point)
            return
        }
        if let mapper = targetMapper {
            // The workspace pointer moves freely across tiles; the Mac pointer
            // follows only where that is safe (see WorkspaceInputTargeting).
            guard let point = mapper.mapRelativePointer(phase: pointerHeldButton == nil ? .hover : .drag, dx: dx, dy: dy,
                                                        followsView: followsView ?? trackpadPoints) else { return }
            postPointerMotion(to: point)
            return
        }
        let g = displayGeometry()
        guard let start = reentry.origin(cursor: currentCursor(), in: g.bounds, pixelScale: g.scale) else { return }
        let divisor = trackpadPoints ? 1 : g.scale
        let point = InputCoordinateMapper.clamp(CGPoint(x: start.point.x + dx / divisor, y: start.point.y + dy / divisor),
                                                into: g.bounds, pixelScale: g.scale)
        reentry.note(point, in: g.bounds)
        postPointerMotion(to: point)
    }

    private static func activeDisplayBounds(at point: CGPoint) -> CGRect? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success,
              count > 0, CGDisplayIsActive(display) != 0 else { return nil }
        let bounds = CGDisplayBounds(display)
        return bounds.contains(point) ? bounds : nil
    }

    /// A plain move with no button, bringing the cursor onto this display before a press or
    /// scroll that started while it was elsewhere.
    private func postMouseMoved(to point: CGPoint) {
        guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                 mouseCursorPosition: point, mouseButton: .left) else { return }
        move.flags = heldModifiers.flags   // see `MouseEventFlags`'s doc
        eventSink.post(move)
    }

    private func postPointerMotion(to point: CGPoint) {
        let type: CGEventType
        let button: CGMouseButton
        if let held = pointerHeldButton {
            type = held == .left ? .leftMouseDragged : .rightMouseDragged
            button = held
        } else {
            type = .mouseMoved
            button = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: button) else { return }
        if pointerHeldButton != nil {
            event.setIntegerValueField(.mouseEventClickState, value: pointerHeldClickCount)
        }
        event.flags = heldModifiers.flags   // see `MouseEventFlags`'s doc
        eventSink.post(event)
    }

    /// Presses `button` down at the Mac's *current* cursor position —
    /// never a touch location, matching the chord/precision-tap product
    /// rule ("the physical centroid of the fingers should not teleport the
    /// cursor"). Mirror/Extend: only on this display. With the cursor on
    /// another display it is first moved to this session's re-entry point,
    /// so a click never lands on a display the receiver isn't showing.
    func handlePointerDown(button: PointerButton, clickCount: Int, desktopTrackpad: Bool = false,
                           workspacePoint: CGPoint? = nil) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.pointerButton(button)) else { return }
        guard pointerHeldButton == nil else { return }
        let cgButton: CGMouseButton = button == .left ? .left : .right
        let type: CGEventType = button == .left ? .leftMouseDown : .rightMouseDown
        let point: CGPoint
        if desktopTrackpad {
            point = currentCursor()
        } else if let mapper = targetMapper {
            guard let mapped = mapper.mapPointer(phase: .down, x: workspacePoint.map { Double($0.x) },
                                                  y: workspacePoint.map { Double($0.y) },
                                                  dx: 0, dy: 0) else { return }
            point = mapped
        } else {
            let g = displayGeometry()
            guard let start = reentry.origin(cursor: currentCursor(), in: g.bounds, pixelScale: g.scale) else { return }
            if !start.cursorOnDisplay { postMouseMoved(to: start.point) }
            point = start.point
        }
        guard inputIsAllowed(.pointerButton(button)) else { return }
        let clickState = Int64(max(clickCount, 1))
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        // See `MouseEventFlags`'s doc: a plain click carries exactly
        // OpenDisplay's own intentionally-held modifiers (empty, unless the
        // control tray latched one) — never whatever ambient/global
        // modifier state happens to be set from an unrelated synthetic
        // event (e.g. a system-gesture keyboard shortcut still reporting
        // Control down), which a left-unset `.flags` would otherwise
        // silently inherit and macOS could read as a Control-click.
        event.flags = heldModifiers.flags
        eventSink.post(event)
        pointerHeldButton = cgButton
        pointerHeldClickCount = clickState
        pointerHeldOnDesktop = desktopTrackpad
    }

    /// Releases `button` at the Mac's current cursor position.
    func handlePointerUp(button: PointerButton, clickCount: Int) {
        inputLock.lock()
        defer { inputLock.unlock() }
        // No `inputIsAllowed()` gate on the up path: an up matching a
        // down already posted must always be free to release the button,
        // exactly like legacy touch's `"ended"`/`"cancelled"` handling.
        let cgButton: CGMouseButton = button == .left ? .left : .right
        // Window mode: the release always ends the workspace's drag binding,
        // even when its press was refused (nothing was pressed on the Mac).
        let mapped = pointerHeldOnDesktop ? nil : targetMapper?.mapPointer(phase: .up, x: nil, y: nil, dx: 0, dy: 0)
        // Only the episode that pressed it releases it (an unlock in between released it already).
        guard releaseIsAllowed() else { return }
        guard pointerHeldButton == cgButton else { return }   // no matching down (already released)
        let type: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp
        let point = mapped ?? currentCursor()
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(clickCount, 1)))
        event.flags = heldModifiers.flags   // see `MouseEventFlags`'s doc
        eventSink.post(event)
        pointerHeldButton = nil
        pointerHeldOnDesktop = false
    }

    func handleProximity(entering: Bool, x: Double, y: Double) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed() else { return }
        if let mapper = targetMapper {
            guard let p = mapper.mapPointer(phase: .hover, x: x, y: y, dx: 0, dy: 0) else { return }
            setProximity(entering: entering, at: p)
            return
        }
        setProximity(entering: entering, at: screenPoint(nx: x, ny: y))
    }

    // MARK: - Keyboard (M4)

    /// Committed Unicode text from the software/hardware keyboard's text
    /// path. Injected as one paired key-down/up carrying the whole string,
    /// so multi-scalar clusters (emoji, accented composed characters) post
    /// as a single event pair.
    func handleKeyboardText(_ text: String) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.text(text)), keyboardTargetReady(), let units = KeyboardTextPlanner.plan(text) else { return }
        postUnicodeText(units)
    }

    /// An atomic special key from the software keyboard (no held state to
    /// track — down and up post back to back). `exactModifiers`: post with
    /// exactly `modifiers`, never adding the held ones (`KeyEventFlags`).
    func handleKeyboardPress(_ usage: HIDKeyUsage, modifiers: [String] = [], exactModifiers: Bool = false) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.key(usage, modifiers: modifiers)), keyboardTargetReady() else { return }
        let flags = KeyEventFlags.compose(named: modifiers, held: heldModifiers.flags, exact: exactModifiers)
        #if DEBUG
        if usage == .deleteOrBackspace, privacyGate.allowsInput {   // nothing typed on the lock screen is logged
            Log.info("keyboardDebug: posting usage=42 keyCode=\(usage.keyCode) down")
        }
        #endif
        postKeyEvent(keyCode: usage.keyCode, keyDown: true, flags: flags)
        #if DEBUG
        if usage == .deleteOrBackspace, privacyGate.allowsInput {   // nothing typed on the lock screen is logged
            Log.info("keyboardDebug: posting usage=42 keyCode=\(usage.keyCode) up")
        }
        #endif
        postKeyEvent(keyCode: usage.keyCode, keyDown: false, flags: flags)
    }

    func handleModifier(name: String, down: Bool) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(down ? .modifier(name) : .release), let modifier = ControlModifier(rawValue: name) else { return }
        if down {
            guard keyboardTargetReady(), heldModifiers.down(modifier) else { return }
            postKeyEvent(keyCode: modifier.keyCode, keyDown: true, flags: heldModifiers.flags)
        } else {
            guard heldModifiers.up(modifier) else { return }
            postKeyEvent(keyCode: modifier.keyCode, keyDown: false, flags: heldModifiers.flags)
        }
    }

    /// A hardware key going down. A duplicate down for an already-held key
    /// is ignored rather than re-posted — unless it is marked `repeat` (a
    /// receiving Mac's own key repeat), which posts an auto-repeat key-down
    /// for the held key.
    ///
    /// `exactModifiers`: the key posts with exactly `modifiers`, never adding
    /// the held ones, and keeps those flags for its repeats and its up (and a
    /// cancellation) whatever those messages say, so a modifier latched or
    /// released mid-hold can't change it.
    func handleKeyboardDown(usage: HIDKeyUsage, modifiers: [String], isRepeat: Bool = false,
                            exactModifiers: Bool = false) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed(.key(usage, modifiers: modifiers)), keyboardTargetReady() else { return }
        if isRepeat {
            guard heldKeys.allowsRepeat(usage) else { return }
            let flags = heldKeys.exactFlags(for: usage)
                ?? KeyEventFlags.compose(named: modifiers, held: heldModifiers.flags, exact: exactModifiers)
            postKeyEvent(keyCode: usage.keyCode, keyDown: true, flags: flags, autorepeat: true)
            return
        }
        let exact = exactModifiers ? KeyModifier.flags(named: modifiers) : nil
        guard heldKeys.down(usage, exactFlags: exact) else { return }
        postKeyEvent(keyCode: usage.keyCode, keyDown: true,
                     flags: exact ?? KeyEventFlags.compose(named: modifiers, held: heldModifiers.flags, exact: false))
    }

    /// The matching release. A spurious up for a key that isn't held (e.g.
    /// after cancellation already released it) is ignored. A key that went
    /// down with exact modifiers goes up with the same flags.
    func handleKeyboardUp(usage: HIDKeyUsage, modifiers: [String], exactModifiers: Bool = false) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard releaseIsAllowed() else { return }
        let stored = heldKeys.exactFlags(for: usage)
        guard heldKeys.up(usage) else { return }
        postKeyEvent(keyCode: usage.keyCode, keyDown: false,
                     flags: stored ?? KeyEventFlags.compose(named: modifiers, held: heldModifiers.flags,
                                                            exact: exactModifiers))
    }

    private func postKeyEvent(keyCode: CGKeyCode, keyDown: Bool, flags: CGEventFlags, autorepeat: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else { return }
        event.flags = flags
        if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        eventSink.post(event)
    }

    /// Attaching the Unicode string to both the key-down and key-up events is
    /// the conventional pattern for `CGEventKeyboardSetUnicodeString`
    /// (mirrored by, among others, Apple's own Quartz Event Services sample
    /// code and every widely used open-source Unicode-typing utility built
    /// on this API): text insertion is driven by the *key-down* event alone
    /// — `keyUp` is never routed through `insertText:`/IME processing, so
    /// carrying the string there cannot cause a second insertion. It matters
    /// only because some apps read the string back off whichever event they
    /// inspect (e.g. matching a down/up pair by content for key-repeat or
    /// event-tap logic); omitting it from `up` risks that pairing seeing a
    /// down for one character and an empty up, not a correctness issue for
    /// insertion itself. Post as one down/up pair per commit either way.
    ///
    /// `.flags` is set explicitly to `KeyboardTextFlags.committed` (always
    /// empty) rather than left at whatever `CGEventCreateKeyboardEvent`
    /// defaults to for this event source — a real-device incident showed
    /// plain typed text ("t") acting as a Command shortcut (Chrome opened a
    /// new tab) after a modified hardware key combo, because an unset
    /// `.flags` on a `.hidSystemState`-sourced event can inherit whatever
    /// modifier state is currently ambient rather than reading as "none".
    /// Committed text must never carry a modifier regardless of what any
    /// other key event recently posted, so both events state that
    /// explicitly instead of relying on a default.
    private func postUnicodeText(_ units: [unichar]) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return }
        down.flags = KeyboardTextFlags.committed
        up.flags = KeyboardTextFlags.committed
        down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        eventSink.post(down)
        eventSink.post(up)
    }

    /// The control-message gate is duplicated here under the input lock so an
    /// OFF transition cannot race an event that already passed its outer gate.
    /// A login session that is switched out (Fast User Switching) never
    /// injects: someone else is using the Mac (`LoginSessionConsole`).
    /// `event`: what this is, for the lock screen view's filter (anything not named is `.other`).
    private func inputIsAllowed(_ event: LockScreenInputEvent = .other) -> Bool {
        guard EffectiveInputAuthorization.allowed(masterEnabled: InputPolicy.allowsInput(),
                                                   sessionGranted: sessionInputGrant.get()),
              LoginSessionConsole.shared.isOnConsole else {
            cancelActiveInputLocked()
            return false
        }
        // Locked (or can't tell): nothing reaches the lock screen or a window behind it, whatever
        // the grant (`MacPrivacyGate`), except, while this receiver shows the lock screen and the
        // Mac says it's locked, that view's own input, and only what the login window needs.
        guard let episode = currentEpisode() else {
            cancelActiveInputLocked()
            return false
        }
        releaseHeldInputFromAnotherEpisode(episode)
        // Made in another episode (typed for a lock screen view that has ended, or desktop input
        // while a view is live): never acts here.
        guard eventEpisode == episode else { return false }
        if case .lockScreen = episode, !LockScreenInputFilter.allows(event) { return false }
        heldEpisode = episode
        return true
    }

    /// The episode the Mac is in now: the desktop (unlocked), the live lock screen view (locked,
    /// this receiver showing it), or none (locked otherwise: nothing goes).
    private func currentEpisode() -> InputEpisode? {
        if privacyGate.allowsInput { return .desktop }
        guard privacyGate.state == .locked, let view = lockScreenGate?.view else { return nil }
        return .lockScreen(view: view)
    }

    /// Held input pressed in one episode is released before anything of another acts: a key, a
    /// modifier or a drag from the lock screen never carries over into the unlocked desktop, and
    /// none from the desktop into the lock screen. Releases go with click count 0 where it has one.
    private func releaseHeldInputFromAnotherEpisode(_ episode: InputEpisode?) {
        if let held = heldEpisode, held != episode { cancelActiveInputLocked() }
    }

    /// Releases (key up, button up): only the episode that pressed it releases it, and only while
    /// the Mac is still in that episode; otherwise the episode change has released it already.
    private func releaseIsAllowed() -> Bool {
        releaseHeldInputFromAnotherEpisode(currentEpisode())
        return heldEpisode != nil && heldEpisode == eventEpisode
    }

    func handlePencil(phase: String, x: Double, y: Double,
                      pressure: Double, azimuth: Double, altitude: Double,
                      rotation: Double) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard inputIsAllowed() else { return }
        // TODO: Wire Apple Pencil Pro barrel roll (UIKit rollAngle) once hardware
        // is available for testing. rotation on the wire is always 0 for now.
        _ = rotation
        if let mapper = targetMapper {
            let mapPhase: InputMapPhase
            switch phase {
            case "down": mapPhase = .down
            case "move": mapPhase = penDown ? .drag : .hover
            case "up": mapPhase = .up
            default: mapPhase = .hover
            }
            if let mapped = mapper.mapPointer(phase: mapPhase, x: x, y: y, dx: 0, dy: 0) {
                mappedOverride = mapped
            } else if mapPhase == .up, penDown {
                mappedOverride = currentCursor()
            } else {
                return
            }
        }
        defer { mappedOverride = nil }
        let p = screenPoint(nx: x, ny: y)
        if phase == "down", !inRange {
            setProximity(entering: true, at: p)
        }
        let (tiltX, tiltY) = deriveTilt(azimuth: azimuth, altitude: altitude)

        switch phase {
        case "down":
            postTabletPoint(phase: .down, x: x, y: y, pressure: pressure,
                            tiltX: tiltX, tiltY: tiltY, rotation: 0)
            penDown = true
        case "move":
            if penDown {
                postTabletPoint(phase: .drag, x: x, y: y, pressure: pressure,
                                tiltX: tiltX, tiltY: tiltY, rotation: 0)
            } else {
                postTabletPoint(phase: .hover, x: x, y: y, pressure: 0,
                                tiltX: tiltX, tiltY: tiltY, rotation: 0)
            }
        case "up":
            if penDown {
                postTabletPoint(phase: .up, x: x, y: y, pressure: 0,
                                tiltX: tiltX, tiltY: tiltY, rotation: 0)
                penDown = false
            }
        case "hover":
            if penDown {
                postTabletPoint(phase: .up, x: x, y: y, pressure: 0,
                                tiltX: tiltX, tiltY: tiltY, rotation: 0)
                penDown = false
            }
            postTabletPoint(phase: .hover, x: x, y: y, pressure: 0,
                            tiltX: tiltX, tiltY: tiltY, rotation: 0)
        default:
            return
        }
    }

    private func setProximity(entering: Bool, at p: CGPoint) {
        guard entering != inRange else { return }
        inRange = entering
        postProximityEvent(entering: entering, at: p)
    }

    private func postProximityEvent(entering: Bool, at p: CGPoint) {
        guard let ev = CGEvent(source: source) else { return }
        ev.type = .tabletProximity
        ev.location = p
        ev.setIntegerValueField(.tabletProximityEventVendorID, value: tabletVendorID)
        ev.setIntegerValueField(.tabletProximityEventTabletID, value: tabletProductID)
        ev.setIntegerValueField(.tabletProximityEventPointerID, value: pointerID)
        ev.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        ev.setIntegerValueField(.tabletProximityEventSystemTabletID, value: 0)
        ev.setIntegerValueField(.tabletProximityEventPointerType, value: entering ? 1 : 0)
        ev.setIntegerValueField(.tabletProximityEventVendorPointerType, value: vendorPointerType)
        ev.setIntegerValueField(.tabletProximityEventCapabilityMask, value: capabilityMask)
        ev.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        ev.flags = .maskNonCoalesced
        eventSink.post(ev)
    }

    private enum PointPhase { case down, drag, up, hover }

    private func postTabletPoint(phase: PointPhase, x: Double?, y: Double?,
                                 pressure: Double, tiltX: Double, tiltY: Double,
                                 rotation: Double, cancelClick: Bool = false) {
        let p: CGPoint
        if let nx = x, let ny = y { p = screenPoint(nx: nx, ny: ny) }
        else { p = currentCursor() }

        let type: CGEventType
        switch phase {
        case .down:  type = .leftMouseDown
        case .drag:  type = .leftMouseDragged
        case .up:    type = .leftMouseUp
        case .hover: type = .mouseMoved
        }

        guard let ev = CGEvent(mouseEventSource: source, mouseType: type,
                               mouseCursorPosition: p, mouseButton: .left) else { return }
        ev.setIntegerValueField(.mouseEventDeltaX, value: 0)
        ev.setIntegerValueField(.mouseEventDeltaY, value: 0)
        ev.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        ev.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        ev.setDoubleValueField(.mouseEventPressure, value: pressure)
        ev.setIntegerValueField(.tabletEventPointPressure, value: TabletPressure.pointPressure(pressure))
        ev.setDoubleValueField(.tabletEventTiltX, value: tiltX)
        ev.setDoubleValueField(.tabletEventTiltY, value: tiltY)
        ev.setDoubleValueField(.tabletEventRotation, value: rotation)
        switch phase {
        case .down:
            ev.setIntegerValueField(.mouseEventClickState, value: Int64(beginPenClickSession(at: p)))
        case .up:
            let clickState = cancelClick ? 0 : finishPenClickSession(at: p)
            ev.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        case .drag, .hover:
            break
        }
        ev.flags = .maskNonCoalesced
        eventSink.post(ev)
    }

    private func penClickStateForMouseDown(at point: CGPoint) -> Int {
        let now = CFAbsoluteTimeGetCurrent()
        guard let last = penLastClick,
              now - last.upTime <= SystemClickMetrics.interval else {
            return 1
        }
        let dx = point.x - last.downLocation.x
        let dy = point.y - last.downLocation.y
        guard hypot(dx, dy) <= SystemClickMetrics.distance else { return 1 }
        return last.clickState + 1
    }

    private func beginPenClickSession(at point: CGPoint) -> Int {
        let state = penClickStateForMouseDown(at: point)
        penClickSession = PenClickSession(downLocation: point, clickState: state)
        return state
    }

    /// Returns click state for the matching pen mouse-up. Extends the multi-click
    /// chain only when down→up displacement is within the system threshold.
    private func finishPenClickSession(at upLocation: CGPoint) -> Int {
        guard let session = penClickSession else { return 1 }
        penClickSession = nil

        let dx = upLocation.x - session.downLocation.x
        let dy = upLocation.y - session.downLocation.y
        if hypot(dx, dy) <= SystemClickMetrics.distance {
            penLastClick = PenCompletedClick(
                upTime: CFAbsoluteTimeGetCurrent(),
                downLocation: session.downLocation,
                clickState: session.clickState
            )
        } else {
            penLastClick = nil
        }
        return session.clickState
    }

    /// UIKit altitude is radians from the surface (pi/2 = upright); CGEvent tilt
    /// is a unit vector in -1...1, so normalize rather than pass radians through
    /// (unnormalized, a flat pen reads 1.57 and apps that scale tilt by 90 report
    /// impossible angles).
    private func deriveTilt(azimuth: Double, altitude: Double) -> (Double, Double) {
        let mag = min(max(0, Double.pi / 2 - altitude) / (Double.pi / 2), 1)
        return (sin(azimuth) * mag, cos(azimuth) * mag)
    }

    /// Global CG point for a normalized video coordinate on this injector's
    /// target display — the same mapping touch/pointer input uses.
    /// The Mac point under video point `x`/`y`. In Window mode it goes through
    /// the tile under it (nil over gaps and letterbox).
    func globalPoint(x: Double, y: Double) -> CGPoint? {
        if let mapper = inputLock.withLock({ targetMapper }) { return mapper.locate(x: x, y: y) }
        return InputCoordinateMapper.point(x: x, y: y, in: CGDisplayBounds(displayID))
    }

    private func screenPoint(nx: Double, ny: Double) -> CGPoint {
        if let mappedOverride { return mappedOverride }
        let g = displayGeometry()
        return InputCoordinateMapper.point(x: nx, y: ny, in: g.bounds, pixelScale: g.scale)
    }

    private func currentCursor() -> CGPoint {
        if let cursorLocator { return cursorLocator() }
        return CGEvent(source: source)?.location ?? .zero
    }

    /// This display's bounds (global points) and pixels per point (2 when unknown).
    private func displayGeometry() -> (bounds: CGRect, scale: Double) {
        let bounds = CGDisplayBounds(displayID)
        let scale = bounds.width > 0 ? Double(CGDisplayPixelsWide(displayID)) / bounds.width : 2
        return (bounds, scale > 0 ? scale : 2)
    }

    /// Mirror/Extend: where receiver input takes over on this display while the Mac cursor is
    /// elsewhere (`DisplayReentryPoint`), normalized to the display: the last spot the cursor
    /// was seen here, else the centre. Normalized, so it is right for the display's current
    /// bounds. Read only, and safe from any thread (the cursor echo poll reads it off the
    /// input path).
    func reentryNormalizedPoint() -> CGPoint {
        inputLock.lock()
        defer { inputLock.unlock() }
        return reentry.normalized ?? CGPoint(x: 0.5, y: 0.5)
    }

    /// Mirror/Extend: the Mac cursor was seen at `p` (global points). When that is on this
    /// display it becomes this session's re-entry point (`DisplayReentryPoint`). Read only:
    /// never moves the cursor.
    func noteCursor(_ p: CGPoint) {
        inputLock.lock()
        defer { inputLock.unlock() }
        guard targetMapper == nil else { return }
        reentry.note(p, in: CGDisplayBounds(displayID))
    }
}
