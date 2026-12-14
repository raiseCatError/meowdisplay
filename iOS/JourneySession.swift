import SwiftUI

enum JourneyPairingState {
    enum Identity { case new, known, changed }

    case compare(name: String, code: String, identity: Identity, authenticating: Bool)
    case waiting(name: String, committing: Bool)
}

struct JourneyPairing: View {
    let state: JourneyPairingState
    var confirm: () -> Void = {}
    var cancel: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                switch state {
                case let .compare(name, code, identity, authenticating):
                    PairingComparison(name: name, code: code, repeatPairing: identity != .new,
                                      identityChanged: identity == .changed)
                    if authenticating {
                        Text("Finish confirming your identity on this device.")
                    }
                    Button(action: confirm) {
                        Text(identity == .new ? "Codes Match" : "Pair Again")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(authenticating)
                    cancelButton
                case let .waiting(name, committing):
                    Image(systemName: "laptopcomputer").font(.largeTitle).accessibilityHidden(true)
                    Text(committing ? "Finishing pairing" : "Check \(name)")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if committing {
                        Text("Keep both apps open.")
                    } else {
                        Text("Confirm the code on your Mac. If asked, use Touch ID or your Mac password there.")
                        cancelButton
                    }
                }
            }
            .multilineTextAlignment(.center)
            .controlSize(.large)
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .interactiveDismissDisabled()
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel, action: cancel)
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
    }
}

struct JourneyWaiting: View {
    enum Reason { case permission, picture, delayed }

    let reason: Reason
    let mac: String
    var home: (() -> Void)?
    var disconnect: () -> Void = {}

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                message
                ScrollView { message.frame(maxWidth: .infinity) }
            }
        }
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityAddTraits(.isModal)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(mac, systemImage: "laptopcomputer")
                .font(.headline).foregroundStyle(.secondary)
            switch reason {
            case .permission:
                title("Continue on your Mac")
                Text("MeowDisplay needs Screen Recording to show you the picture.")
                Text("On your Mac, open MeowDisplay and follow the steps in System Settings. If macOS asks, choose Quit & Reopen.")
                    .foregroundStyle(.secondary)
                Text("Keep this app open. If the session ends, tap Connect again.")
            case .picture:
                title("Waiting for the picture")
                Text("You’re connected. Keep this app open.")
            case .delayed:
                title("Still waiting for the picture")
                Text("Check that your Mac is awake and look for a message in MeowDisplay. If nothing changes, disconnect and try again.")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(alignment: .leading, spacing: 8) { actions }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(26)
        .frame(maxWidth: 490, alignment: .leading)
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.title.bold()).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var actions: some View {
        if let home {
            Button("Back to Home", action: home).buttonStyle(.bordered)
        }
        Button("Disconnect", role: .destructive, action: disconnect).buttonStyle(.bordered)
    }
}

/// A transient invitation beside the real controls. A receipt is earned only by
/// choosing to open or dismiss it. The callout never covers the picture with a blur.
struct JourneyControlTip: View {
    /// Try the upper margin first. Omit the hint when there is no clear
    /// space between the controls, panes and physical screen divisions.
    static func placement(in safe: CGRect, avoiding obstacles: [CGRect]) -> CGPoint? {
        guard safe.width >= 224, safe.height >= 80, !safe.isNull else { return nil }
        let width = min(340, safe.width - 24)
        for y in [safe.minY + 44, safe.minY + 108, safe.minY + 172] {
            for x in [safe.midX, safe.maxX - width / 2 - 12, safe.minX + width / 2 + 12] {
                let area = CGRect(x: x - width / 2, y: y - 36, width: width, height: 72)
                // Keep a visible gap: rectangles that only share an edge do not intersect.
                let clearance = area.insetBy(dx: -8, dy: -8)
                if safe.contains(area), !obstacles.contains(where: clearance.intersects) {
                    return CGPoint(x: x, y: y)
                }
            }
        }
        return nil
    }

    var glass = false
    var show: () -> Void = {}
    var dismiss: () -> Void = {}
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            Button(action: show) {
                ViewThatFits(in: .horizontal) {
                    Label("Explore controls", systemImage: "hand.tap").fixedSize()
                    Image(systemName: "hand.tap")
                }
                    .font(.subheadline.bold())
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Explore controls")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.subheadline.bold())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss controls tip")
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .background {
            if #available(iOS 26, macOS 26, *), glass, !solid, contrast != .increased {
                Capsule().fill(.black.opacity(0.35)).glassEffect(.clear, in: Capsule())
            } else {
                Capsule().fill(Color(white: 0.14))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.32)))
            }
        }
    }
}

struct JourneyControlGuide: View {
    enum Lesson: CaseIterable, Identifiable {
        case touch, trackpad, keyboard, session
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .touch: "Touch"
            case .trackpad: "Trackpad"
            case .keyboard: "Keyboard"
            case .session: "Session"
            }
        }

        var symbol: String {
            switch self {
            case .touch: "hand.tap"
            case .trackpad: "rectangle.and.hand.point.up.left"
            case .keyboard: "keyboard"
            case .session: "gearshape"
            }
        }
    }

    @State var lesson: Lesson = .touch
    @State private var bold = false
    var viewOnly = false
    var natural = true
    var done: () -> Void = {}

    init(lesson: Lesson = .touch, viewOnly: Bool = false, natural: Bool = true, done: @escaping () -> Void = {}) {
        _lesson = State(initialValue: lesson)
        self.viewOnly = viewOnly
        self.natural = natural
        self.done = done
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Essential controls").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: done).frame(minHeight: 44)
                }
                if viewOnly {
                    Label("Viewing only. To click or type, choose Request Control in your session and check your Mac.", systemImage: "eye")
                        .font(.callout)
                }
                Text("Try the buttons here. Nothing goes to your Mac.")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(Lesson.allCases) { item in
                        Button {
                            lesson = item
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: item.symbol).font(.title2)
                                Text(item.title).font(.callout)
                            }
                            .frame(maxWidth: .infinity, minHeight: 74)
                            .padding(6)
                            .background(Color.accentColor.opacity(lesson == item ? 0.11 : 0),
                                        in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(lesson == item ? Color.accentColor : Color.secondary.opacity(0.3),
                                              lineWidth: lesson == item ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(lesson == item ? .isSelected : [])
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(lesson.title).font(.headline).accessibilityAddTraits(.isHeader)
                    switch lesson {
                    case .touch:
                        Text(natural ? "Tap to click. Swipe to scroll. Press, then move to drag. Touch and hold to right-click."
                                     : "Tap to click where you touch. Change how you scroll and drag in Settings under Input.")
                    case .trackpad:
                        Text("Choose Trackpad in Settings under Input. Slide one finger to move the pointer, then tap to click.")
                    case .keyboard:
                        Text("Click a text field on the Mac, then tap the keyboard button to type. Tap ⌘ before a letter to use a shortcut.")
                    case .session:
                        Text("Tap the gear for Settings. Touch and hold it for Session Actions. Back to Home keeps the session open. Disconnect ends it.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                if lesson == .keyboard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Try making this line bold.").bold(bold)
                        Button("⌘ B") { bold.toggle() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .accessibilityLabel("Command B")
                            .accessibilityValue(bold ? "Bold" : "Regular")
                    }
                }
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
