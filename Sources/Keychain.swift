import Foundation
import Security

enum Keychain {
  private static let base: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "ClaudeSearch",
    kSecAttrAccount as String: "typesafe",
  ]

  static func apiKey() -> String? {
    if let env = ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"], !env.isEmpty { return env }
    var q = base
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }

  @discardableResult
  static func setApiKey(_ key: String) -> Bool {
    SecItemDelete(base as CFDictionary)
    var q = base
    q[kSecValueData as String] = Data(key.utf8)
    return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
  }
}
