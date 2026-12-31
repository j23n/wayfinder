import Foundation
import Security

/// Sign-ins, in the system's keychain. They stay on this device.
struct Keychain: Sendable {
    var service = "com.j23n.wayfinder"

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecUseDataProtectionKeychain: true]
    }

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        var q = query(name), found: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write(_ value: (some Encodable)?, _ name: String) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return }
        var q = query(name)
        q[kSecValueData] = data
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
