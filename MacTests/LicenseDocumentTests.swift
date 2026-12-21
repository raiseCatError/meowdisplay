import XCTest

final class LicenseDocumentTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The page shows every line of the texts the apps carry, in order.
    func testParagraphsLoseNoText() throws {
        for path in ["LICENSE", "MacReceiver/ThirdPartyNotices.txt", "iOS/ThirdPartyNotices.txt"] {
            let text = try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
            func lines(_ text: String) -> [String] {
                text.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
            }
            let paragraphs = LicenseDocument.paragraphs(of: text)
            XCTAssertEqual(paragraphs.flatMap(lines), lines(text), path)
            XCTAssertGreaterThan(paragraphs.count, 50, path)
        }
    }

    func testDocumentsAreTheOnesTheAppCarries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Test.app/Contents")
        let framework = app.appendingPathComponent("Frameworks/MeowTailnet.framework/Resources")
        let resources = app.appendingPathComponent("Resources")
        for folder in [framework, resources] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("license".utf8).write(to: resources.appendingPathComponent("LICENSE"))
        try Data("third\n\nparty".utf8).write(to: resources.appendingPathComponent("ThirdPartyNotices.txt"))

        func documents() throws -> [LicenseDocument] {
            LicenseDocument.all(in: try XCTUnwrap(Bundle(path: root.appendingPathComponent("Test.app").path)))
        }
        XCTAssertEqual(try documents().map(\.id), ["app", "thirdParty"])
        XCTAssertEqual(try documents().last?.paragraphs(), ["third", "party"])
    }
}
