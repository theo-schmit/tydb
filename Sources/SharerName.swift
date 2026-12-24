import Foundation
import Security

/// The sharer's name for Discord posts ("Shared by <name> via tyDB iOS"). Phone-only: kept in the shared
/// Keychain access group the share extension already reads (same service as the share queue config), never
/// sent to the site, the resolver, feedback reports or logs.
public enum SharerName {
    public static let maxLength = 30
    private static let account = "sharer-name"

    /// The saved name, read at send time; nil when none is set.
    public static var current: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ShareConstant.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
              let data = ref as? Data else { return nil }
        let name = clean(String(decoding: data, as: UTF8.self))
        return name.isEmpty ? nil : name
    }

    /// Saves the cleaned name, or clears it when nil or blank.
    public static func save(_ raw: String?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ShareConstant.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        let name = clean(raw ?? "")
        guard !name.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(name.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Trimmed, one line (any run of whitespace or newlines becomes one space), at most 30 characters.
    public static func clean(_ raw: String) -> String {
        let oneLine = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return String(oneLine.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Backslash-escapes Discord markdown, mention and link syntax so a name renders as typed.
    public static func escaped(_ name: String) -> String {
        let special: Set<Character> = ["\\", "*", "_", "~", "`", "|", ">", "<", "#", "-", "[", "]", "(", ")", "@", ":", "!", "+", "."]
        return name.reduce(into: "") { out, ch in
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
    }
}

/// `await window.webkit.messageHandlers.tydbSharerName.postMessage('name')`: the site asks at flag time for
/// "flagged by <name>". Only tyDB's own https main frame gets the saved name; everyone else gets nil.
public enum FlagNameBridge {
    public static let handlerName = "tydbSharerName"

    /// Reads the name at call time, so a change in the menu applies to the next flag.
    public static func reply(isMainFrame: Bool, scheme: String, host: String) -> String? {
        guard isMainFrame, scheme.lowercased() == "https", TyDBSite.isOwnExact(host) else { return nil }
        return SharerName.current
    }
}
