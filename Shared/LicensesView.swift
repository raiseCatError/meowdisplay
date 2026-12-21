import SwiftUI

/// The license texts an app carries: MeowDisplay's own (LICENSE), the third-party notices
/// (scripts/ci/third_party_notices.py writes and checks them), and Built-In Tailscale's own when
/// its framework is in this build.
struct LicenseDocument: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL

    static func all(in bundle: Bundle = .main) -> [LicenseDocument] {
        let tailnet = bundle.privateFrameworksURL
            .flatMap { Bundle(url: $0.appendingPathComponent("MeowTailnet.framework")) }
        let found: [(id: String, title: String, url: URL?)] = [
            ("app", "MeowDisplay", bundle.url(forResource: "LICENSE", withExtension: nil)),
            ("thirdParty", String(localized: "Third-Party Software"),
             bundle.url(forResource: "ThirdPartyNotices", withExtension: "txt")),
            ("tailscale", String(localized: "Built-In Tailscale"),
             tailnet?.url(forResource: "NOTICES", withExtension: "txt")),
        ]
        return found.compactMap { item in item.url.map { LicenseDocument(id: item.id, title: item.title, url: $0) } }
    }

    /// The text in pieces small enough to lay out lazily, split at blank lines.
    static func paragraphs(of text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.allSatisfy(\.isWhitespace) }
    }

    func paragraphs() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Self.paragraphs(of: text)
    }
}

private struct LicenseTextView: View {
    let document: LicenseDocument
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(verbatim: paragraph)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.footnote)
            .textSelection(.enabled)
            .padding()
        }
        .task(id: document) { paragraphs = document.paragraphs() }
    }
}

/// Settings ▸ About ▸ Licenses. On iPhone and iPad a page of the settings, on the Mac a sheet.
struct LicensesView: View {
    private let documents = LicenseDocument.all()

    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    @State private var selection = "app"

    var body: some View {
        VStack(spacing: 0) {
            Picker("Licenses", selection: $selection) {
                ForEach(documents) { Text(verbatim: $0.title).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()
            Divider()
            if let document = documents.first(where: { $0.id == selection }) {
                // A new identity, so each text opens at its top.
                LicenseTextView(document: document).id(document.id)
            } else {
                Spacer()
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: 520)
    }
    #else
    var body: some View {
        List(documents) { document in
            NavigationLink(document.title) {
                LicenseTextView(document: document)
                    .navigationTitle(document.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif
}
