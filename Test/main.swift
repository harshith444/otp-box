import AppKit
import Network
import SQLite3
import SwiftUI

var failed = 0
var passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1 } else { failed += 1; print("FAIL  \(what)") }
}

// MARK: Code finder
let samples: [(String, String?)] = [
    ("482913 is your Amazon OTP. Do not share it with anyone.", "482913"),
    ("Your verification code is 004512", "004512"),
    ("G-284913 is your Google verification code.", "284913"),
    ("[Uber] Your code: 4821. Never share this code.", "4821"),
    ("Your Chase one-time code is 482 913. We'll never call for it.", "482913"),
    ("Dear Customer, 739201 is the OTP for your txn of INR 5000.00 at AMAZON on card ending 4321. Valid for 10 mins.", "739201"),
    ("OTP for txn of Rs 2500 on your card ending 9876 is 551203.", "551203"),
    ("Use verification code 91827364 for Facebook", "91827364"),
    ("Your login code is K7PX2Q", "K7PX2Q"),
    ("Verify your email\n\nEnter this code to sign in:\n\n718 204\n\nThis code expires in 10 minutes.\nOrder 55512345", "718204"),
    ("Your Apple ID Code is: 384756. Don't share it with anyone.\n@apple.com #384756 %apple.com", "384756"),
    ("Your PIN is 2026", "2026"),
    ("DoorDash: Your verification code is 553201. Call 8005551234 for help", "553201"),
    ("Your order 48291334 has shipped. Track it online.", nil),
    ("Use code SAVE20 for 20% off your next order", nil),
    ("Call me at 4085551234 tomorrow", nil),
    ("Deliver to zip code 94105", nil),
    ("Payment of $482913 received. Thank you.", nil),
    ("Meeting moved to 2026, see you there", nil),
    ("Never share your OTP with anyone. Call 18002666 for help.", nil),
    ("Your statement for account 12345678 is ready", nil),
]
for (text, want) in samples {
    let got = CodeFinder.find(in: text)
    check(got == want, "\"\(text.prefix(60))\" wanted \(want ?? "nothing"), got \(got ?? "nothing")")
}
check(CodeFinder.service(in: "[Uber] Your code: 4821") == "Uber", "name from brackets")
check(CodeFinder.service(in: "DoorDash: Your verification code is 553201") == "DoorDash", "name from prefix")
check(CodeFinder.service(in: "482913 is your Amazon OTP") == "Amazon", "name from sentence")

// MARK: Email parser
func crlf(_ s: String) -> Data { Data(s.replacingOccurrences(of: "\n", with: "\r\n").utf8) }
let html = "<html><head><style>.a{width:600123px}</style></head><body><p>Your sign-in code is</p><h1>615&nbsp;204</h1><p>Expires soon</p></body></html>"
let multipart = crlf("""
From: =?UTF-8?B?\(Data("Netflix".utf8).base64EncodedString())?= <info@account.netflix.com>
Subject: =?UTF-8?Q?Your_sign-in_code?=
Content-Type: multipart/alternative;
 boundary="xyz"

--xyz
Content-Type: text/html; charset=utf-8
Content-Transfer-Encoding: base64

\(Data(html.utf8).base64EncodedString(options: .lineLength76Characters))
--xyz--
""")
let parsed = Mime.parse(multipart)
check(parsed.senderName == "Netflix" && parsed.senderAddress == "info@account.netflix.com", "email sender")
check(parsed.subject == "Your sign-in code", "email subject")
check(CodeFinder.find(in: parsed.subject + "\n" + parsed.text) == "615204", "code inside HTML email, got \(parsed.text)")
let qp = Mime.parse(crlf("From: a@b.com\nSubject: Hi\nContent-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable\n\nYour code is 77=\n1234 caf=C3=A9"))
check(qp.text.contains("771234 café"), "quoted-printable email, got \(qp.text)")

// MARK: Texts reader, on a made-up database
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("otpbox-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let path = folder.appendingPathComponent("chat.db").path
var db: OpaquePointer?
sqlite3_open(path, &db)
func sql(_ s: String) { if sqlite3_exec(db, s, nil, nil, nil) != SQLITE_OK { check(false, "test database: \(s)") } }
sql("CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, date INTEGER, handle_id INTEGER, is_from_me INTEGER)")
sql("CREATE TABLE handle(ROWID INTEGER PRIMARY KEY, id TEXT)")
sql("INSERT INTO handle VALUES(1,'262966')")
func stamp(_ secondsAgo: Double) -> Int64 { Int64((Date().timeIntervalSinceReferenceDate - secondsAgo) * 1e9) }
sql("INSERT INTO message VALUES(1,'old','Your code is 111111',NULL,\(stamp(9000)),1,0)")
sql("INSERT INTO message VALUES(2,'new','Your code is 222222',NULL,\(stamp(5)),1,0)")
sql("INSERT INTO message VALUES(3,'mine','Your code is 333333',NULL,\(stamp(4)),1,1)")
let reader = try! TextsReader(path: path, since: Date().addingTimeInterval(-600))
let firstRead = try! reader.newTexts()
check(firstRead.map(\.id) == ["text-new"], "reads only new incoming texts, got \(firstRead.map(\.id))")
let long = "Your code is 444444 " + String(repeating: "x", count: 200)
let packed: [UInt8] = Array("streamtyped NSString".utf8) + [1, 0x94, 0x84, 1, 0x2B, 0x81, UInt8(long.utf8.count & 255), UInt8(long.utf8.count >> 8)] + Array(long.utf8) + [0x86]
sql("INSERT INTO message VALUES(4,'packed',NULL,x'\(packed.map { String(format: "%02x", $0) }.joined())',\(stamp(1)),1,0)")
check(try! reader.newTexts().first?.text == long, "reads packed texts that arrive later")
check(try! reader.newTexts().isEmpty, "does not read a text twice")
check((try? TextsReader(path: folder.path + "/nope.db", since: Date())) == nil, "missing file is reported")

// MARK: App rules
@MainActor func appRules() {
    let m = Model(store: nil)
    m.receive(Incoming(id: "1", source: "Texts", sender: "262966", text: "[Uber] Your code: 4821", date: Date(), isMail: false))
    m.receive(Incoming(id: "1", source: "Texts", sender: "262966", text: "[Uber] Your code: 4821", date: Date(), isMail: false))
    m.receive(Incoming(id: "2", source: "Texts", sender: "262966", text: "Your code is 999999", date: Date().addingTimeInterval(-700), isMail: false))
    check(m.codes.map(\.value) == ["4821"], "one entry per message, old ones ignored")
    m.dropOld(now: Date().addingTimeInterval(601))
    check(m.codes.isEmpty, "codes vanish after 10 minutes")

    let board = NSPasteboard(name: .init("otpbox-test"))
    Clipboard.copy("123456", to: board, clearAfter: 0.2)
    check(board.string(forType: .string) == "123456", "copy works")
    check(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true, "copy is marked secret")
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    check(board.string(forType: .string) == nil, "clipboard is wiped")
    check((try? IMAPClient.quote("a\r\nA2 DELETE INBOX")) == nil, "hidden commands in a password are refused")
}

// MARK: Email client, against a pretend server on this Mac
final class PretendServer: @unchecked Sendable {
    let listener = try! NWListener(using: .tcp, on: .any)
    let queue = DispatchQueue(label: "pretend")
    var heard: [String] = []
    var connections: [NWConnection] = []
    var delivered = false

    func start() async -> NWEndpoint.Port {
        listener.newConnectionHandler = { c in
            self.connections.append(c)
            c.start(queue: self.queue)
            self.say(c, "* OK hello\r\n")
            self.listen(c, Data())
        }
        return await withCheckedContinuation { k in
            listener.stateUpdateHandler = { if case .ready = $0 { k.resume(returning: self.listener.port!) } }
            listener.start(queue: queue)
        }
    }
    func say(_ c: NWConnection, _ s: String) { c.send(content: Data(s.utf8), completion: .idempotent) }
    func listen(_ c: NWConnection, _ old: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 9999) { d, _, _, e in
            guard let d, e == nil else { return }
            var b = old + d
            while let r = b.range(of: Data([13, 10])) {
                self.answer(c, String(decoding: b[..<r.lowerBound], as: UTF8.self))
                b = Data(b[r.upperBound...])
            }
            self.listen(c, b)
        }
    }
    var idleTag = ""
    func answer(_ c: NWConnection, _ line: String) {
        heard.append(line)
        let p = line.split(separator: " ", maxSplits: 1).map(String.init)
        let (t, cmd) = (p[0], p.count > 1 ? p[1] : "")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        if line == "DONE" { return say(c, "\(idleTag) OK done\r\n") }
        if cmd.hasPrefix("LOGIN") { return say(c, cmd.contains("\"right\"") ? "\(t) OK in\r\n" : "\(t) NO bad\r\n") }
        if cmd == "IDLE" {
            idleTag = t
            say(c, "+ idling\r\n")
            if !delivered { delivered = true; queue.asyncAfter(deadline: .now() + 0.3) { self.say(c, "* 2 EXISTS\r\n") } }
            return
        }
        if cmd.hasPrefix("UID SEARCH SINCE") { return say(c, "* SEARCH 7\r\n\(t) OK\r\n") }
        if cmd.hasPrefix("UID SEARCH") { return say(c, "* SEARCH \(delivered ? 8 : 7)\r\n\(t) OK\r\n") }
        if cmd.contains("INTERNALDATE") {
            let uid = cmd.split(separator: " ")[2]
            let when = Date().addingTimeInterval(uid == "7" ? -5000 : -2)
            return say(c, "* 1 FETCH (UID \(uid) INTERNALDATE \"\(f.string(from: when))\")\r\n\(t) OK\r\n")
        }
        if cmd.contains("BODY") { say(c, "* 2 FETCH (UID 8 BODY[]<0> {\(multipart.count)}\r\n" + String(decoding: multipart, as: UTF8.self) + ")\r\n\(t) OK\r\n"); return }
        say(c, "\(t) OK\r\n")
    }
}

@MainActor func emailClient() async {
    let server = PretendServer()
    let port = await server.start()
    let make = { IMAPClient(testing: NWConnection(host: "127.0.0.1", port: port, using: .tcp)) }
    var got: [Incoming] = []
    var states: [SourceState] = []
    let job = Task { await MailWatcher.watch(source: "me@test", keepFor: 600, makeClient: make, user: "me@test", password: { "right" }, status: { states.append($0) }, deliver: { got.append($0) }) }
    for _ in 0..<50 where got.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    job.cancel()
    check(got.count == 1 && CodeFinder.find(in: got.first?.text ?? "") == "615204", "new email is pushed and its code found")
    check(states.contains(.live), "email source goes on")
    let log = server.queue.sync { server.heard }
    check(!log.contains { $0.contains("FETCH 7 (BODY") }, "older email is never opened")
    let allowed = ["LOGIN", "EXAMINE", "UID SEARCH", "UID FETCH", "IDLE"]
    check(log.allSatisfy { l in l == "DONE" || allowed.contains { l.contains(" " + $0) } } && !log.contains { $0.contains("BODY[") }, "only read-only commands are sent")

    var bad: [SourceState] = []
    let before = server.queue.sync { server.connections.count }
    await MailWatcher.watch(source: "x", keepFor: 600, makeClient: make, user: "x", password: { "wrong" }, status: { bad.append($0) }, deliver: { _ in })
    check(bad.last == .problem(MailError.badLogin.plain) && server.queue.sync { server.connections.count } == before + 1, "wrong password stops after one try")
    server.listener.cancel()

    if CommandLine.arguments.contains("--online") {
        // Encrypted hello with real servers. No sign-in happens.
        for host in ["imap.gmail.com", "imap.mail.me.com", "imap.mail.yahoo.com"] {
            let c = IMAPClient(host: host)
            do { try await c.connect(); check(true, host); print("ok    encrypted connection to \(host)") } catch { check(false, "connect to \(host): \(error)") }
            c.close()
        }
        // Same real server, reached by its number: its certificate is for another name, so it must be refused.
        let info = CFHostCreateWithName(nil, "imap.gmail.com" as CFString).takeRetainedValue()
        CFHostStartInfoResolution(info, .addresses, nil)
        let list = CFHostGetAddressing(info, nil)?.takeUnretainedValue() as? [Data] ?? []
        let v4 = list.first { $0.count == MemoryLayout<sockaddr_in>.size }!
        let number = v4[4..<8].map(String.init).joined(separator: ".")
        let plain = NWConnection(host: .init(number), port: 993, using: .tcp)
        let reachable = await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            var done = false
            plain.stateUpdateHandler = { s in
                if done { return }
                switch s {
                case .ready: done = true; k.resume(returning: true)
                case .failed, .waiting: done = true; k.resume(returning: false)
                default: break
                }
            }
            plain.start(queue: .main)
        }
        plain.cancel()
        check(reachable, "server can be reached by number")
        let c = IMAPClient(host: number)
        do { try await c.connect(); check(false, "wrong certificate accepted") } catch { check(true, ""); print("ok    wrong certificate refused") }
    }
}

// MARK: Pictures of the screens, with made-up codes
@MainActor func picture<V: View>(_ view: V, _ name: String, in dir: String) {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
}
@MainActor func pictures(_ dir: String) {
    func c(_ v: String, _ n: String, _ from: String, _ src: String, _ ago: Double) -> Code { Code(id: n, value: v, name: n, sender: from, source: src, date: Date().addingTimeInterval(-ago)) }
    let acc = [MailAccount(email: "first@gmail.com", host: "imap.gmail.com"), MailAccount(email: "second@yahoo.com", host: "imap.mail.yahoo.com")]
    let m = Model(store: nil)
    m.preview(codes: [c("482913", "Amazon", "262966", "Texts", 8), c("615204", "Netflix", "info@account.netflix.com", "first@gmail.com", 75), c("K7PX2Q", "Steam", "noreply@steampowered.com", "second@yahoo.com", 260)], accounts: acc, texts: .live, mail: ["first@gmail.com": .live, "second@yahoo.com": .live])
    m.copied = "Netflix"
    picture(CodesView(model: m), "codes", in: dir)
    let e = Model(store: nil)
    e.preview(codes: [], accounts: [], texts: .needsAccess, mail: [:])
    picture(CodesView(model: e), "empty", in: dir)
    m.preview(codes: [], accounts: acc, texts: .live, mail: ["first@gmail.com": .live, "second@yahoo.com": .problem(MailError.badLogin.plain)])
    picture(EmailsView(model: m), "emails", in: dir)
}

_ = NSApplication.shared
MainActor.assumeIsolated { appRules() }
var finished = false
Task { @MainActor in await emailClient(); finished = true }
while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
if let i = CommandLine.arguments.firstIndex(of: "--pictures") { MainActor.assumeIsolated { pictures(CommandLine.arguments[i + 1]) } }
sqlite3_close(db)
try? FileManager.default.removeItem(at: folder)
print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
