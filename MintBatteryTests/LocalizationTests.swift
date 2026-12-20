import Foundation
import Testing

/// Korean is the language of the code. Every text also needs an English one, which users of all other
/// languages see.
struct LocalizationTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "MintBattery")

    private struct Catalog: Decodable {
        struct Entry: Decodable { let localizations: [String: Localization]? }
        struct Localization: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
            /// One, or one for each plural form.
            var units: [Unit] { [stringUnit].compactMap(\.self) + (variations?.plural.values.map(\.stringUnit) ?? []) }
        }
        struct Variations: Decodable { let plural: [String: Form] }
        struct Form: Decodable { let stringUnit: Unit }
        struct Unit: Decodable { let state, value: String }

        let strings: [String: Entry]
    }

    private static func catalog(_ name: String) throws -> Catalog {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: folder.appending(path: "\(name).xcstrings")))
    }

    /// The kind of each placeholder by its position, such as `[1: "@", 2: "lld"]`.
    private static func placeholders(_ text: String) -> [Int: String] {
        var found: [Int: String] = [:]
        for match in text.replacing("%%", with: "").matches(of: /%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(@|[hlqLzjt]*[a-zA-Z])/) {
            found[match.1.flatMap { Int($0) } ?? found.count + 1] = String(match.2)
        }
        return found
    }

    @Test func findsPlaceholders() {
        #expect(Self.placeholders("100%% of %@, %lld") == [1: "@", 2: "lld"])
        #expect(Self.placeholders("%2$lld of %1$@") == [1: "@", 2: "lld"])
        #expect(Self.placeholders("85%") == [:])
    }

    /// The Korean texts are in the catalog, too: without any, macOS would show the English ones to
    /// Korean users, because English is the language for all who have no other.
    @Test(arguments: ["Localizable", "InfoPlist"])
    func everyTextIsInBothLanguages(_ name: String) throws {
        let strings = try Self.catalog(name).strings
        #expect(!strings.isEmpty)
        var missing: [String] = [], wrongPlaceholders: [String] = [], wrongPlurals: [String] = []
        for (key, entry) in strings {
            for language in ["ko", "en"] {
                let units = entry.localizations?[language]?.units ?? []
                if units.isEmpty || units.contains(where: { $0.state != "translated" || $0.value.isEmpty }) {
                    missing.append("\(language): \(key)")
                }
                // The keys of InfoPlist are not texts.
                if name == "Localizable", units.contains(where: { Self.placeholders($0.value) != Self.placeholders(key) }) {
                    wrongPlaceholders.append("\(language): \(key)")
                }
            }
            if let forms = entry.localizations?["en"]?.variations?.plural, Set(forms.keys) != ["one", "other"] {
                wrongPlurals.append(key)
            }
        }
        #expect(missing == [])
        #expect(wrongPlaceholders == [])
        #expect(wrongPlurals == [])
    }

    /// Xcode adds new texts to the catalog, but only while the project is open in it.
    @Test func catalogHasEveryKoreanText() throws {
        // Up to three levels of brackets inside an interpolation.
        let literal = /"(?:[^"\\\n]|\\[^(]|\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*"/
        let interpolation = /\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)/
        let keys = Set(try Self.catalog("Localizable").strings.keys.map { $0.replacing(/%(@|lld)/, with: "%") })
        var count = 0, missing: [String] = []
        let files = try #require(FileManager.default.enumerator(at: Self.folder, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: literal) {
                let text = match.output.dropFirst().dropLast().replacing(interpolation, with: "%")
                guard text.contains(/\p{Hangul}/) else { continue }
                count += 1
                if !keys.contains(String(text)) { missing.append(String(text)) }
            }
        }
        #expect(count > 100)
        #expect(missing == [])
    }

    /// What macOS finds in the finished app.
    @Test func appHasEveryTextInBothLanguages() throws {
        #expect(Bundle.main.developmentLocalization == "en")
        for (language, name) in [("ko", "민트배터리"), ("en", "MintBattery")] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for table in ["Localizable", "InfoPlist"] {
                let missing = try Self.catalog(table).strings.keys.filter {
                    bundle.localizedString(forKey: $0, value: "?", table: table) == "?"
                }
                #expect(missing == [], "\(language)")
            }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                #expect(bundle.localizedString(forKey: key, value: nil, table: "InfoPlist") == name)
            }
            #expect(bundle.localizedString(forKey: "민트배터리", value: nil, table: nil) == name)
        }
    }

    @Test func englishCounts() throws {
        let path = try #require(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try #require(Bundle(path: path))
        func text(_ key: String, _ count: Int) -> String {
            String(format: english.localizedString(forKey: key, value: nil, table: nil), locale: Locale(identifier: "en_US"), count)
        }
        #expect(text("%lld회", 0) == "0 cycles")
        #expect(text("%lld회", 1) == "1 cycle")
        #expect(text("%lld회", 1_200) == "1,200 cycles")
        #expect(text("%lld시간", 1) == "1 hour")
        #expect(text("%lld시간", 1_854) == "1,854 hours")
    }
}
