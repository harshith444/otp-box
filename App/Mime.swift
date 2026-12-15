import Foundation

/// Turns a raw email into its sender, subject and plain text.
enum Mime {
    struct Mail {
        var from = ""
        var subject = ""
        var text = ""

        var senderAddress: String {
            guard let a = from.lastIndex(of: "<"), let b = from.lastIndex(of: ">"), a < b else { return from }
            return String(from[from.index(after: a)..<b])
        }
        var senderName: String {
            let name = from.prefix { $0 != "<" }.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            return name.isEmpty ? senderAddress : name
        }
    }

    static func parse(_ data: Data) -> Mail {
        // Latin-1 maps every byte to one character, so no byte is lost before decoding.
        let raw = (String(data: data, encoding: .isoLatin1) ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let (headers, body) = split(raw)
        return Mail(from: words(headers["from"] ?? ""), subject: words(headers["subject"] ?? ""), text: readable(headers, body, depth: 0))
    }

    private static func split(_ raw: String) -> ([String: String], String) {
        let cut = raw.hasPrefix("\n") ? raw.startIndex..<raw.index(after: raw.startIndex) : raw.range(of: "\n\n")
        let head = cut.map { String(raw[..<$0.lowerBound]) } ?? raw
        let body = cut.map { String(raw[$0.upperBound...]) } ?? ""
        var out: [String: String] = [:]
        let unfolded = head.replacingOccurrences(of: #"\n[ \t]+"#, with: " ", options: .regularExpression)
        for line in unfolded.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            if out[key] == nil { out[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
        }
        return (out, body)
    }

    private static func parameter(_ name: String, in header: String) -> String? {
        guard let r = header.range(of: name + #"\s*=\s*("[^"]*"|[^;\s]+)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return header[r].drop { $0 != "=" }.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " \""))
    }

    private static func readable(_ headers: [String: String], _ body: String, depth: Int) -> String {
        let type = headers["content-type"] ?? "text/plain"
        let kind = type.lowercased()
        if kind.hasPrefix("multipart/"), depth < 6, let boundary = parameter("boundary", in: type), !boundary.isEmpty {
            var plain: [String] = []
            var html: [String] = []
            for part in ("\n" + body).components(separatedBy: "\n--" + boundary).dropFirst().prefix(30) {
                if part.hasPrefix("--") { break }
                guard let eol = part.firstIndex(of: "\n") else { continue }
                let (h, b) = split(String(part[part.index(after: eol)...]))
                let text = readable(h, b, depth: depth + 1)
                if (h["content-type"] ?? "").lowercased().hasPrefix("text/html") { html.append(text) } else { plain.append(text) }
            }
            // Both are kept: some senders put the code only in the HTML part.
            return (plain + html).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        guard kind.hasPrefix("text/") else { return "" }
        if (headers["content-disposition"] ?? "").lowercased().hasPrefix("attachment") { return "" }
        let bytes = decode(body, encoding: (headers["content-transfer-encoding"] ?? "").lowercased())
        let text = string(bytes, charset: parameter("charset", in: type) ?? "utf-8")
        return kind.hasPrefix("text/html") ? stripHTML(text) : text
    }

    private static func decode(_ body: String, encoding: String) -> Data {
        switch encoding.trimmingCharacters(in: .whitespaces) {
        case "base64": return base64(body)
        case "quoted-printable": return quoted(body.replacingOccurrences(of: #"=[ \t]*\n"#, with: "", options: .regularExpression))
        default: return body.data(using: .isoLatin1) ?? Data()
        }
    }

    /// Long emails are read only in part, so the end may be cut: keep whole groups of four.
    private static func base64(_ s: String) -> Data {
        let clean = s.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }
        return Data(base64Encoded: String(clean.prefix(clean.count / 4 * 4))) ?? Data()
    }

    private static func quoted(_ s: String) -> Data {
        let b = Array(s.data(using: .isoLatin1) ?? Data())
        var out = Data()
        var i = 0
        while i < b.count {
            if b[i] == 61, i + 2 < b.count, let v = UInt8(String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(v)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return out
    }

    private static func string(_ data: Data, charset: String) -> String {
        let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if cf != kCFStringEncodingInvalidId,
            let s = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)))
        {
            return s
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// "=?UTF-8?B?...?=" in a subject or sender name.
    private static func words(_ s: String) -> String {
        let joined = s.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        let r = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([bqBQ])\?([^?]*)\?="#)
        var out = joined
        for m in r.matches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length)).reversed() {
            let ns = joined as NSString
            let body = ns.substring(with: m.range(at: 3))
            let isB = ns.substring(with: m.range(at: 2)).lowercased() == "b"
            let data = isB ? base64(body) : quoted(body.replacingOccurrences(of: "_", with: " "))
            let charset = ns.substring(with: m.range(at: 1)).components(separatedBy: "*")[0]
            out = (out as NSString).replacingCharacters(in: m.range, with: string(data, charset: charset))
        }
        // Headers may also hold plain UTF-8, which was read as Latin-1 above.
        if let d = out.data(using: .isoLatin1), let utf8 = String(data: d, encoding: .utf8) { return utf8 }
        return out
    }

    /// Text only. Nothing is ever loaded or shown as a web page, so tracking pictures never fire.
    private static func stripHTML(_ html: String) -> String {
        var t = html
        for (pattern, with) in [
            (#"(?is)<(style|script|head|title)\b.*?</\1\s*>"#, " "), (#"(?s)<!--.*?-->"#, " "), (#"\s+"#, " "),
            (#"(?i)<(?:br|/p|/div|/tr|/td|/h[1-6]|/li|/table)\b[^>]*>"#, "\n"), (#"<[^>]*>"#, ""),
        ] { t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        for (a, b) in [("&nbsp;", " "), ("&#160;", " "), ("&zwnj;", ""), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t.replacingOccurrences(of: #"[ \t]*\n\s*"#, with: "\n", options: .regularExpression)
    }
}
