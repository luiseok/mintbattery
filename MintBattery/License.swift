import Foundation

/// Other people's software in the app. The texts are in the folder `Licenses`.
struct License: Identifiable {
    let name: String

    var id: String { name }
    var text: String? {
        Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    static let all = [License(name: "GRDB")]
}
