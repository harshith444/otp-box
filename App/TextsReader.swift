import Foundation
import SQLite3

/// Something that arrived, before we know whether it holds a code.
struct Incoming {
    var id: String
    var source: String
    var sender: String
    var text: String
    var date: Date
    var isMail: Bool
}

/// Reads new texts from the Messages app's own file. Opened read-only: it cannot change or delete anything.
final class TextsReader {
    enum Problem: Error { case noAccess, unreadable }

    static let defaultPath = NSHomeDirectory() + "/Library/Messages/chat.db"
    private var db: OpaquePointer?
    private var lastRow: Int64 = 0

    init(path: String = TextsReader.defaultPath, since: Date) throws {
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw Problem.noAccess
        }
        sqlite3_busy_timeout(db, 500)
        // Start just before the recent texts, so old ones are never read.
        var start: Int64 = 0
        do {
            try run("SELECT COALESCE(MAX(ROWID), 0) FROM message WHERE date < ?1", Int64(since.timeIntervalSinceReferenceDate * 1e9)) {
                start = sqlite3_column_int64($0, 0)
            }
        } catch {
            sqlite3_close(db)
            db = nil
            throw Problem.noAccess
        }
        lastRow = start
    }

    deinit { sqlite3_close(db) }

    func newTexts() throws -> [Incoming] {
        var out: [Incoming] = []
        var row = lastRow
        try run(
            """
            SELECT m.ROWID, m.text, m.attributedBody, m.date, COALESCE(h.id, ''), m.guid
            FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID > ?1 AND m.is_from_me = 0 ORDER BY m.ROWID LIMIT 200
            """, lastRow
        ) { s in
            row = sqlite3_column_int64(s, 0)
            var text = Self.string(s, 1)
            if text.isEmpty, let blob = sqlite3_column_blob(s, 2) {
                text = Self.text(fromAttributedBody: Data(bytes: blob, count: Int(sqlite3_column_bytes(s, 2)))) ?? ""
            }
            guard !text.isEmpty else { return }
            let date = Date(timeIntervalSinceReferenceDate: Double(sqlite3_column_int64(s, 3)) / 1e9)
            out.append(Incoming(id: "text-" + Self.string(s, 5), source: "Texts", sender: Self.string(s, 4), text: text, date: date, isMail: false))
        }
        lastRow = row
        return out
    }

    private static func string(_ s: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(s, column).map { String(cString: $0) } ?? ""
    }

    private func run(_ sql: String, _ arg: Int64, _ each: (OpaquePointer) -> Void) throws {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Problem.unreadable }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, arg)
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: each(s)
            case SQLITE_DONE: return
            default: throw Problem.unreadable
            }
        }
    }

    /// Newer macOS versions keep the text in a packed form: "NSString", a few marker bytes, "+", length, text.
    static func text(fromAttributedBody data: Data) -> String? {
        let b = [UInt8](data)
        guard let name = data.range(of: Data("NSString".utf8)) else { return nil }
        var i = name.upperBound - data.startIndex
        let limit = min(b.count, i + 16)
        while i < limit, b[i] != 0x2B { i += 1 }
        i += 1
        guard i < b.count else { return nil }
        var length = Int(b[i])
        i += 1
        if length == 0x81 || length == 0x82 {
            let width = length == 0x81 ? 2 : 4
            guard i + width <= b.count else { return nil }
            length = (0..<width).reduce(0) { $0 | Int(b[i + $1]) << (8 * $1) }
            i += width
        }
        guard length > 0, i + length <= b.count else { return nil }
        return String(decoding: b[i..<(i + length)], as: UTF8.self)
    }
}
