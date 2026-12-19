import Foundation

/// Other people's software in the app. The texts are in the folder `Licenses`.
struct License: Identifiable {
    let name: String
    /// Several projects use the same text.
    private let file: String

    init(name: String, file: String? = nil) {
        self.name = name
        self.file = file ?? name
    }

    var id: String { name }
    var text: String? {
        Bundle.main.url(forResource: file, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    static let all = [
        License(name: "GRDB"),
        License(name: "libimobiledevice", file: "LGPL-2.1"),
        License(name: "libimobiledevice-glue", file: "LGPL-2.1"),
        License(name: "libplist", file: "LGPL-2.1"),
        // Parts of libplist that are from others.
        License(name: "jsmn"),
        License(name: "time64"),
        License(name: "libusbmuxd", file: "LGPL-2.1"),
        License(name: "OpenSSL"),
    ]
}
