import SwiftUI

/// A release's highlights for this platform (`WhatsNewCatalog`): a title, a short list and one
/// button. The same view on iPhone, iPad and the Mac.
struct WhatsNewView: View {
    let release: WhatsNewRelease
    let platform: WhatsNewPlatform
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("What's New in MeowDisplay \(release.version)",
                         comment: "What's New title; the argument is a version such as 2.2")
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 28)
                    ForEach(release.items(for: platform)) { item in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: item.symbol)
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 30)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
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
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Button(action: onDone) {
                Text("Continue", comment: "What's New: closes the list")
                    .font(.headline)
                    .frame(maxWidth: 360)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("whatsNewContinue")
            .padding(20)
        }
    }
}
