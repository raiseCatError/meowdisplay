import SwiftUI

/// A release's highlights for this platform (`WhatsNewCatalog`): a few large rows for what a
/// person will notice, then a compact "Also New" list, and one way to close.
///
/// - iPhone and iPad: a sheet with a large "What's New" title that folds into the bar as the list
///   scrolls (the system's own scroll-edge treatment), and Continue on a bar that the list
///   scrolls under instead of being cut off.
/// - Mac: a compact window sized to its content, with the app icon, the version in the heading
///   and a default Continue button at the trailing edge.
struct WhatsNewView: View {
    let release: WhatsNewRelease
    let platform: WhatsNewPlatform
    let onDone: () -> Void

    private var highlights: [WhatsNewItem] { release.highlights(for: platform) }
    private var more: [WhatsNewItem] { release.more(for: platform) }

    var body: some View {
        #if os(macOS)
        macBody
        #else
        deviceBody
        #endif
    }

    #if !os(macOS)
    private var deviceBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text("MeowDisplay \(release.version)", comment: "What's New: the release under the title, e.g. MeowDisplay 2.2")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(highlights) { WhatsNewHighlightRow(item: $0) }
                    }
                    if !more.isEmpty { WhatsNewMoreList(items: more) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(Text("What's New", comment: "What's New title"))
            .navigationBarTitleDisplayMode(.large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    Button(action: onDone) {
                        Text("Continue", comment: "What's New: closes the list")
                            .font(.headline)
                            .frame(maxWidth: 420)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("whatsNewContinue")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                }
                .frame(maxWidth: .infinity)
                .background(.bar)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("whatsNewBar")
            }
        }
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("What's New in MeowDisplay \(release.version)",
                     comment: "What's New title; the argument is a version such as 2.2")
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 22)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(highlights) { WhatsNewHighlightRow(item: $0) }
            }
            if !more.isEmpty {
                Divider().padding(.vertical, 18)
                WhatsNewMoreList(items: more)
            }
            HStack {
                Spacer()
                Button(action: onDone) {
                    Text("Continue", comment: "What's New: closes the list")
                        .padding(.horizontal, 8)
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .accessibilityIdentifier("whatsNewContinue")
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
    #endif
}

/// A highlight: the feature's symbol on an accent tile, its name and one sentence.
private struct WhatsNewHighlightRow: View {
    let item: WhatsNewItem
    #if os(macOS)
    @ScaledMetric(relativeTo: .title3) private var tile: CGFloat = 34
    #else
    @ScaledMetric(relativeTo: .title3) private var tile: CGFloat = 44
    #endif

    var body: some View {
        // Capped, so accessibility text sizes keep room for the words beside it.
        let side = min(tile, 58)
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.symbol)
                .font(.system(size: side * 0.46, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(WhatsNewTile(cornerRadius: side * 0.24))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline)
                Text(item.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The accent tile behind a highlight's symbol: a gradient where the OS has one (macOS 13,
/// iOS 16), flat accent on the Mac Receiver's older macOS.
private struct WhatsNewTile: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 13, iOS 16, *) {
            shape.fill(Color.accentColor.gradient)
        } else {
            shape.fill(Color.accentColor)
        }
    }
}

/// The rest of the release: one compact line each.
private struct WhatsNewMoreList: View {
    let items: [WhatsNewItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Also New", comment: "What's New: heading of the shorter list after the highlights")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 22)
                        .accessibilityHidden(true)
                    (Text(item.title).fontWeight(.semibold) + Text("  ") + Text(item.detail).foregroundColor(.secondary))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                // A pause between the name and the sentence.
                .accessibilityLabel(Text(verbatim: "\(item.title), \(item.detail)"))
            }
        }
    }
}
