import AppKit
import Security

/// App passwords live only in the Mac's Keychain.
enum Passwords {
    private static func query(_ email: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.otpbox", kSecAttrAccount as String: email]
    }

    static func save(_ password: String, for email: String) -> Bool {
        remove(email)
        var q = query(email)
        q[kSecValueData as String] = Data(password.utf8)
        q[kSecAttrLabel as String] = "OTP Box (\(email))"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ email: String) throws -> String {
        var q = query(email)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { throw MailError.noPassword }
        return String(decoding: d, as: UTF8.self)
    }

    @discardableResult
    static func remove(_ email: String) -> Bool {
        let s = SecItemDelete(query(email) as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }
}

/// Copies stay on this Mac (not sent to your iPhone or iPad), ask clipboard-history apps
/// not to save them, and are wiped after a minute.
@MainActor
enum Clipboard {
    private static var ours = -1

    static func copy(_ code: String, to board: NSPasteboard = .general, clearAfter: Double = 60) {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(code, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        board.setString("", forType: .init("org.nspasteboard.TransientType"))
        let mine = board.changeCount
        ours = mine
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) {
            if board.changeCount == mine { board.clearContents() }
        }
    }

    static func clearIfOurs() {
        if NSPasteboard.general.changeCount == ours { NSPasteboard.general.clearContents() }
    }
}
