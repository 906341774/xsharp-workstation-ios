import Foundation
import Security

enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.xsharp.workstation.pairing",
         kSecAttrAccount as String: "desktop"]
    }

    static func load() throws -> DeviceLink? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let link = try? JSONDecoder().decode(DeviceLink.self, from: data),
              UUID(uuidString: link.id) != nil, link.secret.count == 32,
              (try? link.channel.directory(link.directory.absoluteString)) != nil
        else { throw StationError.keychain }
        return link
    }

    static func save(_ link: DeviceLink) throws {
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(link)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StationError.keychain }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StationError.keychain }
    }
}
