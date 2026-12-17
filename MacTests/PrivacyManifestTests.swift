import XCTest

/// App Store Connect refuses an iOS build that calls a required-reason API
/// without declaring it in the app's privacy manifest. Pins the iOS
/// manifest's content, keeps it in step with what the iOS target's own
/// sources call, and checks that project.yml copies it into the app bundle.
final class PrivacyManifestTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .resolvingSymlinksInPath()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let manifestPath = "iOS/PrivacyInfo.xcprivacy"

    private func manifest() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repoRoot.appendingPathComponent(Self.manifestPath))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    private func declaredReasons() throws -> [String: [String]] {
        let entries = try XCTUnwrap(manifest()["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var declared: [String: [String]] = [:]
        for entry in entries {
            let category = try XCTUnwrap(entry["NSPrivacyAccessedAPIType"] as? String)
            XCTAssertNil(declared[category], "\(category) is declared twice")
            declared[category] = try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String], category)
        }
        return declared
    }

    func testNoTrackingAndNoCollectedData() throws {
        let manifest = try manifest()
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual(manifest["NSPrivacyTrackingDomains"] as? [String], [])
        let collected = try XCTUnwrap(manifest["NSPrivacyCollectedDataTypes"] as? [Any])
        XCTAssertTrue(collected.isEmpty, "the app collects no data")
    }

    /// Each code is the one Apple documents for how the app uses the API:
    /// CA92.1 — UserDefaults read and written by the app itself (no App
    /// Group); C617.1 — metadata of a file in the app container (Log.swift
    /// sizing its own connection log); 3B52.1 — metadata of files the person
    /// picked (Remote Finder uploads).
    func testDeclaresTheRequiredReasonAPIsWithTheirReasons() throws {
        XCTAssertEqual(try declaredReasons(), [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "3B52.1"],
        ])
    }

    /// A required-reason API newly called from `iOS/` or `Shared/` (both
    /// compiled into the iOS app) must be declared before it can ship, and
    /// a declaration must not outlive its last use. Comments are ignored.
    func testDeclaredCategoriesMatchWhatTheIOSSourcesCall() throws {
        let patterns: [String: [String]] = [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["UserDefaults", "@AppStorage"],
            "NSPrivacyAccessedAPICategoryFileTimestamp": [
                "attributesOfItem", "creationDate", "modificationDate", "contentModificationDateKey",
                "creationDateKey", "getattrlist", "stat(", "fstat(", "fstatat(", "lstat(",
            ],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["systemUptime", "mach_absolute_time"],
            "NSPrivacyAccessedAPICategoryDiskSpace": [
                "volumeAvailableCapacity", "volumeTotalCapacity", "systemFreeSize", "systemSize",
                "statfs(", "statvfs(", "fstatfs(", "fstatvfs(",
            ],
            "NSPrivacyAccessedAPICategoryActiveKeyboards": ["activeInputModes"],
        ]
        var used: Set<String> = []
        for directory in ["iOS", "Shared"] {
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(
                at: Self.repoRoot.appendingPathComponent(directory), includingPropertiesForKeys: nil))
            while let url = enumerator.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let code = try String(contentsOf: url, encoding: .utf8)
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
                    .joined(separator: "\n")
                for (category, needles) in patterns where needles.contains(where: code.contains) {
                    used.insert(category)
                }
            }
        }
        XCTAssertTrue(used.contains("NSPrivacyAccessedAPICategoryUserDefaults"), "the scan found nothing")
        XCTAssertEqual(Set(try declaredReasons().keys), used)
    }

    /// The manifest only counts if it is inside the .app: project.yml must put
    /// it in the iOS target's Copy Bundle Resources, and there must be no
    /// manifest under Shared/, which every target — the Mac apps included —
    /// compiles in.
    func testProjectCopiesTheManifestIntoTheIOSApp() throws {
        let spec = try String(contentsOf: Self.repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let target = try Self.iOSTargetLines(of: spec)
        let entry = try XCTUnwrap(target.firstIndex(of: "- path: \(Self.manifestPath)"),
                                  "the iOS target does not list the manifest")
        XCTAssertEqual(target[entry + 1], "buildPhase: resources")
        XCTAssertEqual(spec.components(separatedBy: "PrivacyInfo.xcprivacy").count - 1, 1,
                       "only the iOS target lists the manifest")

        let shared = try FileManager.default.contentsOfDirectory(
            atPath: Self.repoRoot.appendingPathComponent("Shared").path)
        XCTAssertFalse(shared.contains { $0.hasSuffix(".xcprivacy") })
    }

    /// Export compliance: Built-In Tailscale bundles standard encryption that
    /// is not the operating system's, which App Store Connect documents (the
    /// French declaration where the app is in France), so the iOS app never
    /// declares itself exempt. Until Apple approves that documentation neither
    /// key is set (App Store Connect asks for each build; YES without Apple's
    /// code is refused at upload, error 90592), then both: YES and the code.
    /// Only the iOS target sets them. scripts/ci/export_compliance.py checks
    /// the built IPA the same way.
    func testIOSAppExportComplianceKeysAreAbsentOrComplete() throws {
        let spec = try String(contentsOf: Self.repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let target = try Self.iOSTargetLines(of: spec)
        let all = spec.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let uses = "ITSAppUsesNonExemptEncryption:", code = "ITSEncryptionExportComplianceCode:"
        for key in [uses, code] {
            XCTAssertEqual(all.filter { $0.hasPrefix(key) }.count, target.filter { $0.hasPrefix(key) }.count,
                           "only the iOS target sets \(key)")
        }
        XCTAssertNil(Self.exportComplianceProblem(target))
    }

    func testExportComplianceKeyCombinations() {
        let uses = "ITSAppUsesNonExemptEncryption", code = "ITSEncryptionExportComplianceCode"
        // Valid: neither key, or YES with Apple's code.
        XCTAssertNil(Self.exportComplianceProblem(["UIFileSharingEnabled: true"]))
        XCTAssertNil(Self.exportComplianceProblem(["\(uses): true", "\(code): 1a2b3c4d-5e6f"]))
        // Invalid: exempt, YES alone, a code alone, an empty code, a key twice, not a boolean.
        for lines in [["\(uses): false"], ["\(uses): NO"], ["\(uses): false", "\(code): 1a2b"], ["\(uses): true"],
                      ["\(uses): YES"], ["\(code): 1a2b"], ["\(uses): true", "\(code):"], ["\(uses): true", "\(code): \"\""],
                      ["\(uses): true", "\(code): $(EXPORT_CODE)"], ["\(uses): true", "\(uses): true", "\(code): 1a2b"],
                      ["\(uses): maybe"]] {
            XCTAssertNotNil(Self.exportComplianceProblem(lines), "\(lines)")
        }
    }

    /// Why the target's trimmed project.yml lines hold an invalid export
    /// compliance key combination, or nil when they hold none or YES and a code.
    private static func exportComplianceProblem(_ target: [String]) -> String? {
        func values(_ key: String) -> [String] {
            target.filter { $0.hasPrefix(key + ":") }
                .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) }
        }
        let uses = values("ITSAppUsesNonExemptEncryption"), codes = values("ITSEncryptionExportComplianceCode")
        if uses.count > 1 || codes.count > 1 { return "a key is set twice" }
        if let value = uses.first, value != "true" {
            return value == "false" || value == "NO" ? "declares the app exempt" : "\(value) is not true"
        }
        if let value = codes.first {
            let bare = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if bare.isEmpty || bare.contains("$(") || bare.contains("${") { return "the code is empty or unexpanded" }
        }
        switch (uses.isEmpty, codes.isEmpty) {
        case (true, true), (false, false): return nil
        case (false, true): return "YES without Apple's code (App Store Connect refuses it, 90592)"
        case (true, false): return "a code without YES"
        }
    }

    /// The iOS target's block of project.yml, each line trimmed.
    private static func iOSTargetLines(of spec: String) throws -> [String] {
        let lines = spec.components(separatedBy: "\n")
        let targets = try XCTUnwrap(lines.firstIndex(of: "targets:"))
        let start = try XCTUnwrap(lines[targets...].firstIndex(of: "  OpenSidecariOS:"), "iOS target not found")
        // The block ends at the next key indented as deeply as a target or less.
        let end = lines[(start + 1)...].firstIndex { line in
            let content = line.trimmingCharacters(in: .whitespaces)
            return !content.isEmpty && !content.hasPrefix("#") && line.prefix { $0 == " " }.count <= 2
        } ?? lines.endIndex
        return lines[start..<end].map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
