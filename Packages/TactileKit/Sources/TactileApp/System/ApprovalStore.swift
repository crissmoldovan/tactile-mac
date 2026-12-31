import Foundation
import LocalAuthentication
import Security

/// The app's data protection keychain group is enforced by macOS. Never
/// authorize from editable preferences or portable touchscreen settings.
struct ApprovalStore {
    private func query() throws -> [String: Any] {
        guard let task = SecTaskCreateFromSelf(nil),
              let identifier = SecTaskCopyValueForEntitlement(
                task, "com.apple.application-identifier" as CFString, nil) as? String,
              let bundle = Bundle.main.bundleIdentifier,
              identifier.hasSuffix("." + bundle) else { throw Failure.unavailable }
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: identifier,
                kSecAttrService as String: bundle + ".direct-approvals",
                kSecAttrAccount as String: "v1",
                kSecUseDataProtectionKeychain as String: true,
                kSecUseAuthenticationContext as String: context]
    }

    func read() throws -> DirectApprovals {
        var request = try query()
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return DirectApprovals() }
        guard status == errSecSuccess, let bytes = item as? Data else { throw Failure.unavailable }
        return try JSONDecoder().decode(DirectApprovals.self, from: bytes)
    }

    func write(_ value: DirectApprovals) throws {
        let query = try query()
        if value.items.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
            return
        }
        let bytes = try JSONEncoder().encode(value)
        let fields = [kSecValueData as String: bytes] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, fields)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw Failure.unavailable }
        var request = query
        request[kSecValueData as String] = bytes
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }

    enum Failure: Error { case unavailable }
}
