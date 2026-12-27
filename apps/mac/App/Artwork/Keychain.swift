import Foundation
import Security

/// Keeps the user's own keys. macOS may ask for permission, so call this off the main thread.
enum Keychain {
    struct Failure: Error { let status: OSStatus }

    private static func item(_ name: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Bundle.main.bundleIdentifier ?? "Couchlight",
            kSecAttrAccount: name,
        ]
    }

    static func read(_ name: String) -> String? {
        var query = item(name)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Replaces what was there. `nil` removes it.
    static func save(_ value: String?, as name: String) throws {
        let removed = SecItemDelete(item(name) as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure(status: removed) }
        guard let value else { return }
        var new = item(name)
        new[kSecValueData] = Data(value.utf8)
        new[kSecAttrLabel] = "\(AppInfo.displayName): \(name)"
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }
}
