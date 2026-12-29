import Foundation
import Security

enum Guest {
    private static func query(_ origin: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.huixiang.guest",
         kSecAttrAccount as String: origin.absoluteString]
    }

    static func read(_ origin: URL) -> String? {
        var fields = query(origin)
        fields[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func store(_ identity: String, for origin: URL) {
        guard !identity.isEmpty else { return }
        var fields = query(origin)
        fields[kSecValueData as String] = Data(identity.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        // Never replace an existing identity on an unsolicited server message.
        SecItemAdd(fields as CFDictionary, nil)
    }
}
