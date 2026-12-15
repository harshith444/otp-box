import Foundation

/// Finds a one-time code in a text or email.
/// A number only counts when words such as "code" or "OTP" are close to it,
/// so prices, phone numbers, order numbers and dates are ignored.
enum CodeFinder {
    private static func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let noun =
        #"(?<!zip )(?<!postal )(?<!promo )(?<!coupon )(?<!discount )(?<!area )(?<!country )(?<!referral )(?<!gift )(?:codes?|otp|passcode|pin|one[- ]time password|temporary password|verification number)"#
    private static let keyword = rx(#"\b"# + noun + #"\b"#)

    /// 4 to 8 digits, or "482 913" / "482-913". Never part of a longer number, price, date or phone number.
    private static let digits = rx(
        #"(?<![\w.,$€£₹#+/@*-])(?<!\d[ -])(?:G-)?(\d{3}[ -]\d{3}|\d{4,8})(?![\w%/@*-]|[.,:]\d|[ ]\d)"#)
    private static let mixed = rx(#"(?<![\w-])(?:([A-Z0-9]{3,4}-[A-Z0-9]{3,4})|([A-Z0-9]{5,8}))(?![\w-])"#)

    /// "code is", "OTP:", "code for Amazon is", "PIN -"
    private static let saidBefore = rx(
        #"\b"# + noun + #"\b(?:[^.\n\d]{0,50}?\b(?:is|below)|[^.:\n\d]{0,40}:)?\s*[:=–-]?\s*$"#)
    /// "482913 is your Amazon code"
    private static let saidAfter = rx(#"^\s*(?:is|as)\s+(?:your|the)\b[^\n]{0,60}?\b"# + noun + #"\b"#)
    private static let usedAs = rx(#"\b(?:enter|use|type)\s+(?:code\s+)?$"#)

    /// Words right before a number that mean it is not a code.
    private static let label = rx(
        #"(?:\b(?:order|invoice|ref\w*|ticket|case|account|acct|a/c|customer|booking|tracking|phone|tel|call|card|flight|id|ending(?: in| with)?|digits|rs\.?|inr|usd|to)(?:\s*(?:number|no\.?|id))?\s*[:#.]?\s*)$"#)
    private static let promo = rx(#"\d\s*%|\b(?:off|discount|coupon|promo\w*|voucher|sale|cashback)\b"#)
    private static let links = rx(#"https?://\S+|www\.\S+|\S+@\S+\.\w+"#)
    /// Last line some texts carry for computers: "@amazon.com #482913"
    private static let siteBound = rx(#"(?m)^@[a-z0-9.-]+\s+#([a-z0-9]{4,10})\b"#)

    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    static func find(in raw: String) -> String? {
        let whole = raw as NSString
        if let m = siteBound.firstMatch(in: raw, range: NSRange(location: 0, length: whole.length)) {
            let code = whole.substring(with: m.range(at: 1))
            if code.contains(where: \.isNumber) { return code }
        }

        let text = links.stringByReplacingMatches(
            in: raw.replacingOccurrences(of: "\u{00A0}", with: " "),
            range: NSRange(location: 0, length: (raw as NSString).length), withTemplate: " ")
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let words = keyword.matches(in: text, range: all).map(\.range)
        guard !words.isEmpty else { return nil }

        var best: (code: String, score: Double)?
        func consider(_ range: NSRange, isMixed: Bool) {
            let before = ns.substring(with: NSRange(location: max(0, range.location - 90), length: min(90, range.location)))
            let after = ns.substring(with: NSRange(location: range.upperBound, length: min(90, ns.length - range.upperBound)))
            let value = ns.substring(with: range)
            let explicit = hit(saidBefore, before) || hit(saidAfter, after)

            if isMixed {
                // "Your code is K7PX2Q" counts; "Use code SAVE20 for 20% off" does not.
                guard explicit, value == value.uppercased(), value.contains(where: \.isNumber), value.contains(where: \.isLetter),
                    !hit(promo, before + after)
                else { return }
            }
            if hit(label, before), !hit(saidAfter, after) { return }

            let gap = words.map { w in
                w.upperBound <= range.location ? range.location - w.upperBound : max(0, w.location - range.upperBound)
            }.min() ?? .max
            let lineBefore = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            let lineAfter = after.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
            let alone = (lineBefore + lineAfter).allSatisfy { $0.isWhitespace || $0 == "." }
            guard explicit || gap <= (alone ? 250 : 60) else { return }

            let code = isMixed ? value : value.filter(\.isNumber)
            var score = max(0, 2 - Double(gap) / 60)
            score += code.count == 6 ? 2 : 1
            if explicit { score += 4 }
            if alone { score += 2.5 }
            if hit(usedAs, before) { score += 2 }
            if !isMixed, code.count == 4, code.hasPrefix("19") || code.hasPrefix("20"), !explicit { score -= 4 }
            if score >= 3, score > best?.score ?? 0 { best = (code, score) }
        }
        for m in digits.matches(in: text, range: all) { consider(m.range(at: 1), isMixed: false) }
        for m in mixed.matches(in: text, range: all) { consider(m.range, isMixed: true) }
        return best?.code
    }

    private static let bracket = try! NSRegularExpression(pattern: #"^\s*(?:<#>\s*)?[\[【]([^\]】\n]{2,30})[\]】]"#)
    private static let prefix = try! NSRegularExpression(pattern: #"^\s*(?:<#>\s*)?([A-Z][\w&.' -]{1,24}?)\s*:\s"#)
    private static let yours = try! NSRegularExpression(
        pattern: #"(?i:\byour)\s+([A-Z][\w&.'-]*(?:\s[A-Z][\w&.'-]*)?)\s+(?i:(?:verification|security|login|sign[- ]in|account|one[- ]time|access)\s+)?(?i:code|otp|pin|passcode)\b"#)
    private static let at = try! NSRegularExpression(pattern: #"\b(?:at|for|from|with|to)\s+([A-Z][\w&'-]+)"#)

    /// Who sent it, when a text says so ("Amazon: 482913 is your code").
    static func service(in text: String) -> String? {
        let ns = text as NSString
        for r in [bracket, prefix, yours, at] {
            for m in r.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let generic = name.lowercased().split(separator: " ").allSatisfy {
                    ["your", "verification", "security", "login", "code", "otp", "pin", "the", "account", "inr", "usd", "rs", "txn", "one", "time"]
                        .contains(String($0))
                }
                if !generic { return name }
            }
        }
        return nil
    }
}
