import Foundation
import Testing

/// Texts of the app and the documents never use an interpunct or a bullet, nor a character that looks like
/// one, in either language. Separate items with a comma, or write "and".
struct InterpunctTests {
    private static let forbidden: Set<Unicode.Scalar> = [
        "\u{00B7}", "\u{0387}", "\u{2022}", "\u{2027}", "\u{2219}", "\u{22C5}", "\u{2E31}", "\u{30FB}", "\u{FF65}",
        "\u{318D}", "\u{119E}",
    ]

    /// Where the characters are, also if they are written as an escape such as `\u{B7}`.
    private static func interpuncts(in text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { number, line in
            let escapes = line.matches(of: /\\u\{?([0-9A-Fa-f]{2,6})\}?/).compactMap {
                UInt32($0.1, radix: 16).flatMap(Unicode.Scalar.init)
            }
            return forbidden.isDisjoint(with: Array(line.unicodeScalars) + escapes) ? nil : "\(number + 1): \(line)"
        }
    }

    @Test func findsThem() {
        #expect(Self.interpuncts(in: "85%, 92%\n85% \u{00B7} 92%").count == 1)
        #expect(Self.interpuncts(in: "\u{318D}").count == 1)
        #expect(Self.interpuncts(in: #""85% \u{B7} 92%""#).count == 1)
        #expect(Self.interpuncts(in: #""85% \u00b7 92%""#).count == 1)
        #expect(Self.interpuncts(in: "**CE01, 1.5 - 2").isEmpty)
    }

    @Test func noSourceHasOne() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var count = 0
        for folder in ["MintBattery", "Packages/MintBatteryKit/Sources", "Packages/MintBatteryUSB/Sources"] {
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where ["swift", "xcstrings"].contains(file.pathExtension) {
                count += 1
                let found = Self.interpuncts(in: try String(contentsOf: file, encoding: .utf8))
                #expect(found.isEmpty, "\(file.lastPathComponent)")
            }
        }
        #expect(count > 10)
        // The settings window shows one of them.
        let documents = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        #expect(documents.contains { $0.lastPathComponent == "THIRD_PARTY_NOTICES.md" })
        for document in documents {
            let found = Self.interpuncts(in: try String(contentsOf: document, encoding: .utf8))
            #expect(found.isEmpty, "\(document.lastPathComponent)")
        }
    }
}
