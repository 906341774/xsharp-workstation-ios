import Foundation

enum LocalFiles {
    static func directory(_ url: URL) throws -> URL {
        var folder = url
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attrs[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attrs)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder
    }

    static func load<T: Decodable>(_ url: URL, fallback: T) throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else { return fallback }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// Usage and unexpired code receipts survive unpairing. Neither includes the address or device key.
@MainActor
final class SettingsStore {
    let file: URL
    private(set) var value: Preferences

    init(directory: URL) throws {
        file = directory.appendingPathComponent("preferences.json")
        value = try LocalFiles.load(file, fallback: Preferences())
    }

    func update(_ edit: (inout Preferences) throws -> Void) throws {
        var next = value
        try edit(&next)
        try LocalFiles.save(next, to: file)
        value = next
    }
}
