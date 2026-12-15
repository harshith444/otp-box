import Foundation
import Network

enum MailError: Error {
    case closed, timedOut, badReply, refused, badLogin, badCharacters, noPassword

    var plain: String {
        switch self {
        case .closed, .timedOut: "Lost connection. Trying again."
        case .badReply, .refused: "Mail server sent an odd reply. Trying again."
        case .badLogin: "Sign-in failed. Check the app password."
        case .badCharacters: "Email or password has a character that can't be used."
        case .noPassword: "App password not found. Remove this email and add it again."
        }
    }
}

/// A very small email client. It can only sign in, look at the inbox and wait for new mail.
/// The inbox is opened with EXAMINE (read-only) and mail is read with PEEK, so nothing is
/// ever changed, not even "unread".
actor IMAPClient {
    struct Reply {
        var text: String
        var literals: [Data] = []
    }

    static let bodyLimit = 262_144
    private let link: NWConnection
    private var buffer = Data()
    private var tag = 0
    private var timedOut = false
    private var idling = false

    /// Always encrypted. There is no way to turn that off.
    init(host: String) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        link = NWConnection(host: .init(host), port: 993, using: NWParameters(tls: tls))
    }

    /// Only for the self test, which talks to a pretend server on this Mac.
    init(testing connection: NWConnection) { link = connection }

    func connect() async throws {
        try await limited(20) {
            let states = AsyncStream<NWConnection.State> { c in
                self.link.stateUpdateHandler = { state in
                    c.yield(state)
                    if case .cancelled = state { c.finish() }
                }
            }
            self.link.start(queue: DispatchQueue(label: "otpbox.mail"))
            for await state in states {
                switch state {
                case .ready:
                    _ = try await self.reply()  // the server's hello
                    return
                case .failed, .waiting, .cancelled: throw MailError.closed
                default: continue
                }
            }
            throw MailError.closed
        }
    }

    func signIn(user: String, password: String) async throws {
        do { try await command("LOGIN \(Self.quote(user)) \(Self.quote(password))") } catch MailError.refused { throw MailError.badLogin }
    }

    func openInbox() async throws { try await command("EXAMINE INBOX") }

    func search(_ what: String) async throws -> [Int] {
        try await command("UID SEARCH \(what)")
            .filter { $0.text.uppercased().hasPrefix("* SEARCH") }
            .flatMap { $0.text.split(separator: " ").compactMap { Int($0) } }
    }

    /// Arrival times first, so the content of older mail is never downloaded.
    func arrivalDates(_ uids: [Int]) async throws -> [Int: Date] {
        guard !uids.isEmpty else { return [:] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        var out: [Int: Date] = [:]
        for r in try await command("UID FETCH \(uids.map(String.init).joined(separator: ",")) (UID INTERNALDATE)") {
            guard let u = Self.value(#"UID (\d+)"#, r.text).flatMap({ Int($0) }),
                let d = Self.value(#"INTERNALDATE "([^"]+)""#, r.text)?.trimmingCharacters(in: .whitespaces)
            else { continue }
            out[u] = f.date(from: d)
        }
        return out
    }

    func message(_ uid: Int) async throws -> Data? {
        try await command("UID FETCH \(uid) (BODY.PEEK[]<0.\(Self.bodyLimit)>)").first { !$0.literals.isEmpty }?.literals.first
    }

    /// Waits until the server says something new came in, or a minute passes.
    func waitForMail(atMost seconds: Double = 60) async throws {
        tag += 1
        let t = "A\(tag)"
        try await send("\(t) IDLE\r\n")
        while true {
            let r = try await limited(30) { try await self.reply() }
            if r.text.hasPrefix("+") { break }
            // Servers that can't push: just check again shortly.
            if r.text.hasPrefix(t + " ") { return try await Task.sleep(for: .seconds(10)) }
        }
        idling = true
        let alarm = Task {
            try await Task.sleep(for: .seconds(seconds))
            try await self.endIdle()
        }
        // If the connection died silently, this frees us.
        let dead = Task {
            try await Task.sleep(for: .seconds(seconds + 20))
            self.giveUp()
        }
        defer {
            alarm.cancel()
            dead.cancel()
        }
        while true {
            let r = try await reply()
            if r.text.hasPrefix(t + " ") { return }
            if r.text.uppercased().hasSuffix(" EXISTS") { try await endIdle() }
        }
    }

    private func endIdle() async throws {
        guard idling else { return }
        idling = false
        try await send("DONE\r\n")
    }

    nonisolated func close() { link.cancel() }

    // MARK: - Wire

    @discardableResult
    private func command(_ c: String) async throws -> [Reply] {
        tag += 1
        let t = "A\(tag)"
        try await send("\(t) \(c)\r\n")
        return try await limited(30) {
            var out: [Reply] = []
            while true {
                let r = try await self.reply()
                if r.text.hasPrefix(t + " ") {
                    guard r.text.dropFirst(t.count + 1).uppercased().hasPrefix("OK") else { throw MailError.refused }
                    return out
                }
                guard out.count < 5000 else { throw MailError.badReply }
                out.append(r)
            }
        }
    }

    private func reply() async throws -> Reply {
        var r = Reply(text: "")
        while true {
            let line = String(decoding: try await line(), as: UTF8.self)
            r.text += line
            guard r.text.utf8.count < 1_000_000 else { throw MailError.badReply }
            // "{123}" at the end of a line: the next 123 bytes are raw content.
            guard line.hasSuffix("}"), let open = line.lastIndex(of: "{"), let n = Int(line[line.index(after: open)...].dropLast()) else { return r }
            guard (0...(Self.bodyLimit + 1024)).contains(n) else { throw MailError.badReply }
            while buffer.count < n { try await fill() }
            r.literals.append(Data(buffer.prefix(n)))
            buffer = Data(buffer.dropFirst(n))
        }
    }

    private func line() async throws -> Data {
        while true {
            if let end = buffer.range(of: Data([13, 10])) {
                let out = Data(buffer[..<end.lowerBound])
                buffer = Data(buffer[end.upperBound...])
                return out
            }
            guard buffer.count < 1_000_000 else { throw MailError.badReply }
            try await fill()
        }
    }

    private func fill() async throws {
        let data: Data = try await withCheckedThrowingContinuation { c in
            link.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
                if let data, !data.isEmpty {
                    c.resume(returning: data)
                } else if done || error != nil {
                    c.resume(throwing: MailError.closed)
                } else {
                    c.resume(returning: Data())
                }
            }
        }
        buffer.append(data)
    }

    private func send(_ s: String) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            link.send(content: Data(s.utf8), completion: .contentProcessed { $0 == nil ? c.resume() : c.resume(throwing: MailError.closed) })
        }
    }

    private func limited<T>(_ seconds: Double, _ work: () async throws -> T) async throws -> T {
        let watchdog = Task {
            try await Task.sleep(for: .seconds(seconds))
            self.giveUp()
        }
        defer { watchdog.cancel() }
        do { return try await work() } catch { throw timedOut ? MailError.timedOut : error }
    }

    private func giveUp() {
        timedOut = true
        link.cancel()
    }

    static func quote(_ s: String) throws -> String {
        // A line break here could smuggle in a second command, so only plain characters pass.
        guard s.utf8.allSatisfy({ (32...126).contains($0) }) else { throw MailError.badCharacters }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func value(_ pattern: String, _ s: String) -> String? {
        let r = try! NSRegularExpression(pattern: pattern)
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (s as NSString).substring(with: m.range(at: 1))
    }
}

/// Watches one inbox until it is told to stop.
enum MailWatcher {
    static func watch(
        source: String, keepFor: TimeInterval, makeClient: @escaping () -> IMAPClient, user: String,
        password: @escaping () throws -> String,
        status: @escaping @MainActor (SourceState) -> Void, deliver: @escaping @MainActor (Incoming) -> Void
    ) async {
        var wait = 3.0
        while !Task.isCancelled {
            let client = makeClient()
            do {
                try await withTaskCancellationHandler {
                    await status(.connecting)
                    try await client.connect()
                    try await client.signIn(user: user, password: try password())
                    try await client.openInbox()
                    // Yesterday, because mail servers count days in their own time zone.
                    let day = DateFormatter()
                    day.locale = Locale(identifier: "en_US_POSIX")
                    day.dateFormat = "d-MMM-yyyy"
                    var seen = 0
                    var first = true
                    while !Task.isCancelled {
                        let query = first ? "SINCE \(day.string(from: Date().addingTimeInterval(-86_400)))" : "UID \(seen + 1):*"
                        let uids = try await client.search(query).filter { $0 > seen }.sorted().suffix(25)
                        let dates = try await client.arrivalDates(Array(uids))
                        for uid in uids {
                            guard let date = dates[uid], Date().timeIntervalSince(date) < keepFor else { continue }
                            if let raw = try await client.message(uid) {
                                let m = Mime.parse(raw)
                                let item = Incoming(
                                    id: "mail-\(source)-\(uid)", source: source, sender: m.senderName + "\n" + m.senderAddress,
                                    text: m.subject + "\n" + m.text, date: date, isMail: true)
                                await deliver(item)
                            }
                        }
                        // With an empty inbox the first search finds nothing; "1:*" is then the right next question.
                        seen = max(seen, uids.last ?? 0)
                        first = false
                        wait = 3
                        await status(.live)
                        try await client.waitForMail()
                    }
                } onCancel: {
                    client.close()
                }
            } catch {
                client.close()
                if Task.isCancelled { return }
                let problem = error as? MailError ?? .closed
                await status(.problem(problem.plain))
                // Wrong password: stop, so the mail company doesn't lock the account.
                switch problem {
                case .badLogin, .noPassword, .badCharacters: return
                default: break
                }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 60)
            }
            client.close()
        }
    }
}
