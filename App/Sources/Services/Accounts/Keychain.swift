import Foundation
import Security

/// Keeps sign-ins. A test has its own, because the keychain refuses an app that isn't signed.
protocol Secrets: Sendable {
    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T?
    /// - Returns: false when it couldn't be kept.
    @discardableResult
    func write<T: Encodable>(_ value: T?, _ name: String) -> Bool
}

/// Sign-ins, in the system's keychain.
struct Keychain: Secrets {
    var service = "com.j23n.wayfinder"
    /// Whether iCloud Keychain brings them to the person's other devices. Otherwise they stay on this one.
    var isShared = false

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: isShared]
    }

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        var q = query(name), found: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    func write<T: Encodable>(_ value: T?, _ name: String) -> Bool {
        SecItemDelete(query(name) as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return true }
        var q = query(name)
        q[kSecValueData] = data
        q[kSecAttrAccessible] = isShared ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
