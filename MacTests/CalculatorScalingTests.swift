import XCTest

/// A sheet's cost grows with its length, not with its length times the names it defines.
/// Before the name index, every line searched every defined name (and rebuilt a set of them
/// twice), so a sheet of n assignments cost O(n²): about 1.4 s for 2,500 lines on CI.
final class CalculatorScalingTests: XCTestCase {
    private let smart = CalculatorSmartContext(now: Date(timeIntervalSinceReferenceDate: 800_000_000),
                                               calendar: Calendar(identifier: .gregorian),
                                               timeZone: TimeZone(identifier: "UTC")!,
                                               locale: Locale(identifier: "en_US"))

    private func sheet(_ count: Int) -> [String] {
        (0..<count).map { $0 == 0 ? "v0 = 1" : "v\($0) = v\($0 - 1) + 1" }
    }

    private func seconds(_ lines: [String]) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        let results = CalculatorSheet.evaluate(lines: lines, angle: .degrees, smart: smart)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        XCTAssertEqual(results.last?.value, Decimal(lines.count), "every line evaluated")
        return elapsed
    }

    func testAssignmentHeavySheetsScaleLinearly() {
        _ = seconds(sheet(200))   // warm up the regular expressions
        let small = (0..<3).map { _ in seconds(sheet(1_000)) }.min()!
        let large = (0..<3).map { _ in seconds(sheet(4_000)) }.min()!
        print("CalculatorScaling: 1,000 lines \(String(format: "%.3f", small)) s, 4,000 lines \(String(format: "%.3f", large)) s, ratio \(String(format: "%.2f", large / small))")
        // Four times the lines: about 4x when linear, 16x when quadratic. Allow noise.
        XCTAssertLessThan(large / small, 8, "4,000 lines cost \(large) s against \(small) s for 1,000")
    }
}

/// The name index may offer extra names, never miss one: every defined name that a line holds
/// as a whole word (the test `CalculatorLanguage.normalize` protects names with) is a candidate.
/// Random names and lines over an alphabet with precomposed and decomposed accents, a lone
/// combining mark, digits and separators.
final class CalculatorNamesTests: XCTestCase {
    private let alphabet = ["a", "b", "x", "é", "e\u{301}", "\u{308}", "ß", "1", "2", "_", " ", "+", "*", "(", ")"]

    private func wholeWord(_ name: String, in text: String) -> Bool {
        let pattern = #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}_])"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    func testEveryWholeWordNameIsACandidate() {
        var rng = NamesRandom(seed: 7)
        var checked = 0
        for _ in 0..<2_000 {
            var names: [String] = []
            for _ in 0..<(1 + Int(rng.next() % 6)) {
                var name = ["a", "b", "x", "é", "e\u{301}", "ß"][Int(rng.next() % 6)]
                for _ in 0..<Int(rng.next() % 4) {
                    name += ["a", "b", "é", "e\u{301}", "\u{308}", "1", "_"][Int(rng.next() % 7)]
                }
                // What `CalculatorExpression.assignment(in:)` accepts.
                guard name.first?.isLetter == true, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
                names.append(name.lowercased())
            }
            // A sheet keeps the first spelling of canonically equal names ("é" and "e\u{301}" are
            // one dictionary key), and that spelling is the one matched as a whole word.
            var seen = Set<String>()
            names = names.filter { seen.insert($0).inserted }
            var text = " "
            for _ in 0..<Int(rng.next() % 12) {
                text += rng.next() % 3 == 0 ? (names.isEmpty ? "a" : names[Int(rng.next() % UInt64(names.count))])
                                            : alphabet[Int(rng.next() % UInt64(alphabet.count))]
            }
            text += " "
            let index = CalculatorNames(names)
            let candidates = Set(index.candidates(in: text))
            for name in names where wholeWord(name, in: text) {
                checked += 1
                XCTAssertTrue(candidates.contains(name), "\(name.unicodeScalars.map { String($0.value, radix: 16) }) in "
                              + "\(text.unicodeScalars.map { String($0.value, radix: 16) })")
            }
        }
        XCTAssertGreaterThan(checked, 500, "the generator produced whole-word matches to check")
    }

    func testANameIsItselfAfterTheIndexAndInsideLongerNames() {
        let lines = ["one = 5", "one + 1", "onetwo = 2", "onetwo + one", "x = 3", "2 * x", "café = 4", "café + 1",
                     "cafe\u{301}x = 9", "cafe\u{301}x + 1"]
        let smart = CalculatorSmartContext(now: Date(timeIntervalSinceReferenceDate: 800_000_000),
                                           calendar: Calendar(identifier: .gregorian),
                                           timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))
        let values = CalculatorSheet.evaluate(lines: lines, angle: .degrees, smart: smart).map(\.value)
        XCTAssertEqual(values, [5, 6, 2, 7, 3, 6, 4, 5, 9, 10])
    }
}

private struct NamesRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
