import AppKit
import SwiftUI

enum SourceState: Equatable {
    case connecting, live, needsAccess
    case problem(String)
}

struct Code: Identifiable, Equatable {
    let id: String
    let value: String
    let name: String
    /// The real address or number, so a fake "Amazon" is easy to spot.
    let sender: String
    let source: String
    let date: Date
}

struct MailAccount: Codable, Identifiable, Equatable {
    var email: String
    var host: String
    var id: String { email }

    /// Known mail servers. Others can be typed in by hand.
    static func host(for email: String) -> String? {
        switch email.split(separator: "@").last?.lowercased() {
        case "gmail.com", "googlemail.com": "imap.gmail.com"
        case "icloud.com", "me.com", "mac.com": "imap.mail.me.com"
        case "yahoo.com", "ymail.com", "yahoo.co.in", "yahoo.in", "rocketmail.com": "imap.mail.yahoo.com"
        case "aol.com": "imap.aol.com"
        case "fastmail.com": "imap.fastmail.com"
        case "zoho.com": "imap.zoho.com"
        case "zoho.in": "imap.zoho.in"
        default: nil
        }
    }

    static func isMicrosoft(_ email: String) -> Bool {
        let d = email.split(separator: "@").last?.lowercased() ?? ""
        return ["outlook", "hotmail", "live", "msn"].contains(d.split(separator: ".").first.map(String.init) ?? "")
    }
}

@MainActor
final class Model: ObservableObject {
    /// Codes are dropped this long after they arrive.
    static let keepFor: TimeInterval = 600

    /// Memory only. Never written to disk.
    @Published private(set) var codes: [Code] = []
    @Published private(set) var accounts: [MailAccount] = []
    @Published private(set) var texts: SourceState = .connecting
    @Published private(set) var mail: [String: SourceState] = [:]
    @Published var copied: String?

    private var seen: [String: Date] = [:]
    private var reader: TextsReader?
    private var timer: Timer?
    private var nextTry = Date.distantPast
    private var watchers: [String: Task<Void, Never>] = [:]
    private let store: UserDefaults?

    init(store: UserDefaults? = .standard) {
        self.store = store
        if let d = store?.data(forKey: "accounts") { accounts = (try? JSONDecoder().decode([MailAccount].self, from: d)) ?? [] }
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        accounts.forEach(watch)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map { m in m.accounts.forEach(m.watch) } }
        }
        // Locking the Mac wipes every code at once.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clear() }
        }
    }

    private func tick() {
        dropOld()
        do {
            if reader == nil {
                guard Date() >= nextTry else { return }
                nextTry = Date().addingTimeInterval(5)
                reader = try TextsReader(since: Date().addingTimeInterval(-Self.keepFor))
            }
            try reader?.newTexts().forEach(receive)
            if texts != .live { texts = .live }
        } catch {
            reader = nil
            let now: SourceState = (error as? TextsReader.Problem) == .noAccess ? .needsAccess : .problem("Can't read Messages. Trying again.")
            if texts != now { texts = now }
        }
    }

    func receive(_ m: Incoming) {
        let age = Date().timeIntervalSince(m.date)
        guard age < Self.keepFor, seen[m.id] == nil else { return }
        seen[m.id] = m.date
        guard let value = CodeFinder.find(in: m.text) else { return }
        let parts = m.sender.components(separatedBy: "\n")
        let name = m.isMail ? parts[0] : CodeFinder.service(in: m.text) ?? m.sender
        codes.append(Code(id: m.id, value: value, name: name, sender: parts.last ?? m.sender, source: m.source, date: m.date))
        codes.sort { $0.date > $1.date }
    }

    func dropOld(now: Date = Date()) {
        if codes.contains(where: { now.timeIntervalSince($0.date) >= Self.keepFor }) {
            codes.removeAll { now.timeIntervalSince($0.date) >= Self.keepFor }
        }
        seen = seen.filter { now.timeIntervalSince($0.value) < Self.keepFor * 2 }
    }

    func copy(_ c: Code) {
        Clipboard.copy(c.value)
        copied = c.id
    }

    func clear() {
        codes = []
        copied = nil
        Clipboard.clearIfOurs()
    }

    // MARK: - Emails

    /// Returns what went wrong, or nil when the email was added.
    func add(email raw: String, password rawPassword: String, host: String) async -> String? {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Google shows app passwords with spaces that are not part of the password.
        var password = rawPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if host == "imap.gmail.com" { password = password.replacingOccurrences(of: " ", with: "") }
        let client = IMAPClient(host: host)
        defer { client.close() }
        do {
            try await client.connect()
            try await client.signIn(user: email, password: password)
            try await client.openInbox()
        } catch MailError.badLogin {
            return MailError.badLogin.plain
        } catch MailError.badCharacters {
            return MailError.badCharacters.plain
        } catch {
            return "Can't reach \(host). Check the server name and your internet."
        }
        guard Passwords.save(password, for: email) else { return "Couldn't save to your Keychain." }
        let account = MailAccount(email: email, host: host)
        accounts.removeAll { $0.email == email }
        accounts.append(account)
        save()
        watch(account)
        return nil
    }

    func remove(_ a: MailAccount) {
        watchers.removeValue(forKey: a.email)?.cancel()
        mail[a.email] = nil
        codes.removeAll { $0.source == a.email }
        Passwords.remove(a.email)
        accounts.removeAll { $0.email == a.email }
        save()
    }

    private func save() { store?.set(try? JSONEncoder().encode(accounts), forKey: "accounts") }

    private func watch(_ a: MailAccount) {
        watchers[a.email]?.cancel()
        watchers[a.email] = Task { [weak self] in
            await MailWatcher.watch(
                source: a.email, keepFor: Self.keepFor, makeClient: { IMAPClient(host: a.host) }, user: a.email,
                password: { try Passwords.read(a.email) },
                status: { s in if !Task.isCancelled { self?.mail[a.email] = s } },
                deliver: { m in if !Task.isCancelled { self?.receive(m) } })
        }
    }

    // MARK: - For the self test only

    func preview(codes: [Code], accounts: [MailAccount], texts: SourceState, mail: [String: SourceState]) {
        self.codes = codes
        self.accounts = accounts
        self.texts = texts
        self.mail = mail
    }
}
