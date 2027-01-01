import CoreGraphics
import Foundation

/// Finds sensitive text in text that has already been read. This is the one
/// rule set behind every automatic redaction, in screenshots and elsewhere.
///
/// It is a value without state: no image, no settings, no main actor. Make one
/// with the kinds to look for and use it from any thread, for as many images or
/// video frames as needed.
///
///     let detector = SensitiveTextDetector()  // every kind that is on by default
///     let detector = SensitiveTextDetector(kinds: RedactionPreferences.enabledKinds)  // the user's choice
///
/// **One string.** Ranges are in the string that was passed in:
///
///     for match in detector.matches(in: "password: hunter2") {
///         cover(match.range, match.kind)
///     }
///
/// **Recognized lines**, in any order, with their places. This also finds what
/// no single line shows: a password beside or below its label, the body of a
/// private key, a token that wraps, a card number Vision read in pieces, a CVV
/// beside its card:
///
///     let lines = observations.map { SensitiveTextDetector.Line(text: $0.text, bounds: …) }
///     for (index, range) in SensitiveTextDetector.covering(detector.matches(in: lines)) {
///         let box = observations[index].coverBox(for: range)
///     }
///
/// `Line.bounds` has y pointing up and one unit for both axes, points or
/// pixels: distances are judged by the height of the text. Vision's own boxes
/// are fractions of the image, so multiply them by its size first. A line without
/// a place (an empty or infinite rectangle) is skipped.
///
/// A match says what was found (`kind`) and through it which family that
/// belongs to (`group`) and how much harm it does in the wrong hands
/// (`severity`). Several rules can match the same text, and all of them are
/// returned; `covering(_:)` merges them into one range per place to cover.
///
/// Rules err towards covering: a missed secret gets published, a box too many
/// is seen and undone. The kinds in `Group.technical` match so much ordinary
/// text that they are off by default.
nonisolated struct SensitiveTextDetector: Sendable {

    enum Group: String, CaseIterable, Sendable {
        case personal, payment, secrets, network
        /// Names of systems: they say where something is, not how to get in.
        case technical
    }

    enum Severity: Int, Comparable, Sendable {
        case low, medium
        /// Opens an account, or a wallet.
        case high

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The raw values are stored in the user's settings: never rename one.
    enum Kind: String, CaseIterable, Sendable {
        case email, phone, ssn
        case creditCard = "credit_card", cvv, expiry
        /// `password: hunter2`, `"apiKey": "…"`, `postgres://user:password@…`
        case secretAssignment = "secret_assignment"
        /// Tokens a service marks as its own: `ghp_…`, `xoxb-…`, `sk_live_…`
        case serviceToken = "service_token"
        case awsKey = "aws_key", jwt, bearer
        case privateKey = "private_key", hexKey = "hex_key"
        /// A long generated string without a prefix that says what it opens.
        case randomString = "random_string"
        case ipv4, ipv6, macAddress = "mac_address"
        case url, host, domain

        var group: Group {
            switch self {
            case .email, .phone, .ssn: return .personal
            case .creditCard, .cvv, .expiry: return .payment
            case .secretAssignment, .serviceToken, .awsKey, .jwt, .bearer, .privateKey, .hexKey, .randomString:
                return .secrets
            case .ipv4, .ipv6, .macAddress: return .network
            case .url, .host, .domain: return .technical
            }
        }

        var severity: Severity {
            switch self {
            case .ssn, .creditCard, .cvv, .secretAssignment, .serviceToken, .awsKey, .jwt, .bearer, .privateKey,
                 .hexKey:
                return .high
            case .email, .phone, .randomString, .ipv4, .ipv6, .macAddress: return .medium
            case .expiry, .url, .host, .domain: return .low
            }
        }

        var isOnByDefault: Bool { group != .technical }
    }

    struct Line: Sendable {
        let text: String
        let bounds: CGRect
    }

    struct Match: Sendable {
        /// The line the match is in; 0 for a single string.
        let lineIndex: Int
        let kind: Kind
        let range: Range<String.Index>

        /// The same place in the text that `latin` was made of.
        fileprivate func placed(from latin: String, in text: String) -> Match? {
            guard latin != text else { return self }
            return Range(NSRange(range, in: latin), in: text).map { Match(lineIndex: lineIndex, kind: kind, range: $0) }
        }
    }

    static let defaultKinds = Set(Kind.allCases.filter(\.isOnByDefault))

    let kinds: Set<Kind>

    init(kinds: Set<Kind> = SensitiveTextDetector.defaultKinds) {
        self.kinds = kinds
    }

    func matches(in text: String) -> [Match] {
        let latin = LookalikeLetters.latin(text)
        return matches(in: latin, lineIndex: 0).compactMap { $0.placed(from: latin, in: text) }
    }

    func matches(in lines: [Line]) -> [Match] {
        let latin = lines.map { Line(text: LookalikeLetters.latin($0.text), bounds: $0.bounds) }
        return PIIRedactionPlanner.matches(in: latin, detector: self).compactMap {
            $0.placed(from: latin[$0.lineIndex].text, in: lines[$0.lineIndex].text)
        }
    }

    /// The ranges to cover, one per place: overlapping matches of a line are
    /// merged. In the order of the lines, then of the text.
    static func covering(_ matches: [Match]) -> [(lineIndex: Int, range: Range<String.Index>)] {
        var result: [(lineIndex: Int, range: Range<String.Index>)] = []
        let ordered = matches.sorted {
            ($0.lineIndex, $0.range.lowerBound) < ($1.lineIndex, $1.range.lowerBound)
        }
        for match in ordered {
            if let last = result.last, last.lineIndex == match.lineIndex,
               match.range.lowerBound <= last.range.upperBound {
                let end = max(last.range.upperBound, match.range.upperBound)
                result[result.count - 1].range = last.range.lowerBound..<end
            } else {
                result.append((match.lineIndex, match.range))
            }
        }
        return result
    }

    // MARK: - Rules

    /// One pattern of a kind. `capture` is the part of it to cover, and
    /// `refine` can widen that part or reject it.
    private struct Rule: Sendable {
        typealias Refine = @Sendable (_ text: NSString, _ range: NSRange) -> NSRange?

        let kind: Kind
        let regex: NSRegularExpression
        let capture: Int
        let refine: Refine?

        /// Nil for a pattern that doesn't compile. The tests have a sample for
        /// every pattern below, so none can go missing unnoticed.
        init?(_ kind: Kind, _ pattern: String, caseSensitive: Bool = false, capture: Int = 0, refine: Refine? = nil) {
            guard let regex = try? NSRegularExpression(pattern: pattern,
                                                       options: caseSensitive ? [] : [.caseInsensitive])
            else { return nil }
            self.kind = kind
            self.regex = regex
            self.capture = capture
            self.refine = refine
        }
    }

    func matches(in text: String, lineIndex: Int) -> [Match] {
        guard !text.isEmpty else { return [] }
        let whole = text as NSString
        var found: [Match] = []
        for rule in Self.rules where kinds.contains(rule.kind) {
            for result in rule.regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                var range = result.range(at: rule.capture)
                guard range.location != NSNotFound else { continue }
                if let refine = rule.refine {
                    guard let refined = refine(whole, range) else { continue }
                    range = refined
                }
                guard range.length > 0, let match = Range(range, in: text) else { continue }
                found.append(Match(lineIndex: lineIndex, kind: rule.kind, range: match))
            }
        }
        return found
    }

    private static let rules: [Rule] = [
        // Personal
        // Vision likes to see a space after a dot, on either side of the @.
        Rule(.email, #"(?<![a-z0-9._%+\-])(?:[a-z0-9_%+\-]+\. )?[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}"#),
        Rule(.email, #"(?<![a-z0-9._%+\-])(?:[a-z0-9_%+\-]+\. )?[a-z0-9._%+\-]+@[a-z0-9.\-]+\. ([a-z]{2,24})\b"#,
             refine: commonDomain),
        // North American numbers, then any number written with its country code.
        Rule(.phone, #"(?:\+?1[-.\s]?)?(?:\(?\d{3}\)?[-.\s]?)\d{3}[-.\s]?\d{4}"#),
        Rule(.phone, #"(?<![\w+])\+\d{1,3}(?:[-.\s]?\(?\d{1,4}\)?){2,6}(?!\d)"#, refine: hasDigits(8...15)),
        Rule(.ssn, #"\b\d{3}[-\s]\d{2}[-\s]\d{4}\b"#),

        // Payment
        Rule(.creditCard, #"\d{4}[-\s]*\d{4}[-\s]*\d{4}[-\s]*\d{1,7}"#),
        Rule(.creditCard, #"\d{4}[-\s]*\d{6}[-\s]*\d{5}"#),
        // Space-separated card groups that the two patterns above miss.
        // Three groups minimum, four digits each: two groups of three
        // digits matched things like "2026 2026", "1024 768" and
        // "Total 1234 5678", covering ordinary content with a black box.
        // PIIRedactionPlanner joins cards split across adjacent lines.
        Rule(.creditCard, #"\d{4,6}(?:\s+\d{4,6}){2,4}"#),
        Rule(.cvv, #"(?:CVV|CVC|CSC|CCV)\s*:?\s*\d{3,4}"#),
        Rule(.expiry, #"\b(?:\d{2}[/\-]\d{2,4}|\d{4}[/\-]\d{2})\b"#),

        // Secrets
        Rule(.secretAssignment, PlainSecret.assignment, refine: PlainSecret.assigned),
        Rule(.secretAssignment, PlainSecret.statement, capture: 1, refine: PlainSecret.stated),
        Rule(.secretAssignment, PlainSecret.follower, capture: 1, refine: PlainSecret.following),
        Rule(.secretAssignment, PlainSecret.keyFollower, capture: 1, refine: PlainSecret.followingKey),
        Rule(.secretAssignment, PlainSecret.directive, capture: 1, refine: PlainSecret.directed),
        Rule(.secretAssignment, PlainSecret.option, capture: 1, refine: PlainSecret.argument),
        Rule(.secretAssignment, PlainSecret.shortOption, capture: 1, refine: PlainSecret.argument),
        Rule(.secretAssignment, PlainSecret.element, capture: 1, refine: PlainSecret.written),
        Rule(.secretAssignment, PlainSecret.pair, capture: 1, refine: PlainSecret.written),
        Rule(.secretAssignment, PlainSecret.account, capture: 1, refine: PlainSecret.accountWithPassword),
        Rule(.secretAssignment, PlainSecret.pin, capture: 1),
        // user:password in an address, and in a curl command.
        Rule(.secretAssignment, #"(?<=://)[^\s/:@"']*:[^\s/"']+(?=@)"#),
        // Without its slashes, or with letters in their place: how Vision reads them.
        Rule(.secretAssignment, #"(?<![a-z0-9])"# + schemes + #"\s?:[\s/\\|lI]{0,4}([^\s/:@"']*:\s?[^\s/"']+)(?=@)"#, capture: 1),
        Rule(.secretAssignment, #"\b(?:curl|wget|http)\b[^\n]{0,400}?\s(?:-u|--user)[ =]?["']?([^\s:"']+:[^\s"']+)"#, capture: 1),
        Rule(.secretAssignment, #"\b(?:Set-)?Cookie:\s*[^\n]+"#),
        Rule(.serviceToken, #"(?<![A-Za-z0-9])(?:"# + serviceTokens.joined(separator: "|") + ")",
             caseSensitive: true, refine: serviceToken),
        Rule(.serviceToken, #"(?<![A-Za-z0-9])sk-[A-Za-z0-9_\-]{20,}"#, caseSensitive: true, refine: secretKeyToken),
        // A letter I inside a long run of capitals is often read as l or 1, and
        // out of twenty characters Vision can lose a few.
        Rule(.awsKey, #"\b(?:AK[Il1|]A|ABIA|ACCA|AS[Il1|]A)(?:[0-9A-Z]{14,18}|(?=[A-Z]*[0-9])[0-9A-Z]{10,13})\b"#),
        // Every JSON object starts with {" and so every such token with eyJ.
        Rule(.jwt, #"(?<![A-Za-z0-9])eyJ[A-Za-z0-9_\-]{10,}(?:\.[A-Za-z0-9_\-]+){0,4}"#, caseSensitive: true,
             refine: wholeToken),
        Rule(.bearer, #"(?<![a-z])Bearer\s+(?!(?:tokens?|auth|authentication|authorization)\b)[A-Za-z0-9\-._~+/]+=*"#,
             refine: wholeToken),
        Rule(.bearer, #"\bAuthorization["']?\s*[:=]\s*["']?(?:Basic|Token|ApiKey|Negotiate|NTLM)\s+"#
            // The command that makes it, but not `$TOKEN`.
            + #"(?:\$\([^()\n]+\)|(?!\$(?:\{|(?-i:[A-Z_]{3,})))[^\s"']+)"#),
        Rule(.privateKey, keyHeader + #"(?:[\s\S]*?"# + keyFooter + #"|[^\n]*(?:\n[A-Za-z0-9+/=]{16,})*)"#,
             caseSensitive: true),
        // Whatever stands right in front of it: 0x, or the prefix of a service.
        Rule(.hexKey, #"(?<![0-9a-f])[0-9a-f]{32,}"#),
        Rule(.hexKey, #"(?<![0-9a-z])[0-9a-z|]{32,}"#, refine: misreadHex),
        Rule(.hexKey, #"(?<![0-9a-z])[0-9a-f]{6,}(?: [0-9a-f]{6,}){1,2}(?![0-9a-z])"#, refine: brokenHex),
        // With and without the signs of Base64: a slash also joins the random part
        // of an address to its other parts. A bar in one is a misread l.
        Rule(.randomString, #"(?<![A-Za-z0-9_\-])(?:[A-Za-z0-9_\-]|(?<=[A-Za-z0-9])\|(?=[A-Za-z0-9])){8,}+"#,
             caseSensitive: true, refine: generated),
        Rule(.randomString, #"(?<![A-Za-z0-9+/.:])(?:[A-Za-z0-9+/]|(?<=[A-Za-z0-9])\|(?=[A-Za-z0-9])){8,}+={0,2}"#,
             caseSensitive: true, refine: generated),

        // Network
        Rule(.ipv4, #"(?<![A-Za-z0-9.])(?:\d{1,3}\.){3}\d{1,3}(?!\d|\.\d)(?:/\d{1,2}(?!\d))?"#, refine: ipv4Address),
        Rule(.ipv6, #"(?<![A-Za-z0-9_:.])(?:[0-9a-f]{0,4}:){2,8}(?:(?:\d{1,3}\.){3}\d{1,3}|[0-9a-f]{0,4})"#
             + #"(?:%[A-Za-z0-9_.\-]+)?(?:/\d{1,3})?(?![A-Za-z0-9_])"#, refine: ipv6Address),
        Rule(.macAddress, #"(?<![0-9a-z:\-])[0-9a-f]{2}([:\-])[0-9a-f]{2}(?:\1[0-9a-f]{2}){4}(?![0-9a-z:\-])"#,
             refine: macAddress),

        // Technical identifiers
        Rule(.url, #"(?<![a-z0-9])(?:[a-z][a-z0-9+.\-]{1,15}://|www\.)[^\s<>"'“”]+"#, refine: withoutTrailingPunctuation),
        Rule(.host, #"(?<![a-z0-9._%+\-])[a-z_][a-z0-9._\-]*@[a-z0-9](?:[a-z0-9.\-]*[a-z0-9])?"#, refine: accountOnHost),
        Rule(.host, "(" + domainName + #"):\d{1,5}(?!\d)"#, refine: hostAndPort),
        // ssh db01, scp dump.sql prod-api-1:/tmp: a name with a digit or a dash.
        Rule(.host, #"\b(?:ssh|mosh|telnet)\s+(?:\S+\s+){0,4}?(?:[a-z_][a-z0-9_.\-]*@)?"# + shortHost + #"(?![a-z0-9.])"#,
             capture: 1),
        Rule(.host, #"\b(?:scp|rsync)\b[^\n]{0,400}?\s(?:[a-z_][a-z0-9_.\-]*@)?"# + shortHost + #":\S"#, capture: 1),
        Rule(.domain, domainName, refine: domain),
    ].compactMap { $0 }

    /// What an address with a user and a password starts with.
    private static let schemes = #"(?:postgres(?:ql)?|mysqlx?|mariadb|mongodb(?:\+srv)?|rediss?|amqps?|mqtts?|nats|https?"#
        + #"|ftps?|sftp|ssh|smb|ldaps?|mssql|sqlserver|cockroachdb|clickhouse|neo4j|bolt|imaps?|smtps?|socks5h?)"#

    /// Tokens with a prefix of their own, case-sensitive. Reading them, Vision
    /// mixes up l, I and 1, so prefixes with one of those accept all three. It
    /// can also split a token, so a few characters after the prefix are enough:
    /// `serviceToken` has the last word.
    private static let serviceTokens = [
        #"gh[pousr](?:_[A-Za-z0-9]{8,}|[ \-]?[A-Za-z0-9]{30,})"#, #"g[il1I]thub_pat_[A-Za-z0-9_]{8,}"#,  // GitHub
        #"g[lI1|](?:pat|dt|rt|cbt|ptt|ft|soat|agent|oas|imt)-[A-Za-z0-9_\-]{8,}"#,                       // GitLab
        #"xox[abeoprs]-[A-Za-z0-9\-]{8,}"#, #"xoxe\.xox[bp]-[A-Za-z0-9\-]{8,}"#,                         // Slack
        #"xapp-\d-[A-Za-z0-9\-]{8,}"#, #"hooks\.slack\.com/[a-z]+/[A-Za-z0-9/_\-]{8,}"#,
        #"[srp]k_(?:[lI1|][iIl1|]ve|test)_[A-Za-z0-9]{8,}"#, #"whsec_[A-Za-z0-9+/=]{8,}"#,               // Stripe
        #"[srp]k[_ .\-]?(?:[lLI1|]?[iIl1|]?ve|test)[_ .\-]?[A-Za-z0-9]{20,}"#,
        #"sk-(?:proj|ant|svcacct|admin|or)-[A-Za-z0-9_\-]{8,}"#,                                         // OpenAI, Anthropic
        #"A[IlL1|]za[A-Za-z0-9_\-]{12,}"#, #"GOCSPX-[A-Za-z0-9_\-]{8,}"#, #"ya29\.[A-Za-z0-9_\-]{12,}"#, // Google
        #"npm_[A-Za-z0-9]{12,}"#, #"pyp[il1I]-Ag[A-Za-z0-9_\-]{12,}"#, #"hf_[A-Za-z0-9]{12,}"#,          // npm, PyPI, Hugging Face
        #"SG\.[A-Za-z0-9_\-]{12,}\.[A-Za-z0-9_\-]{8,}"#, #"do[opr]_v1_[a-f0-9]{12,}"#,                   // SendGrid, DigitalOcean
        #"AGE-SECRET-KEY-[1lI|][A-Za-z0-9]{8,}"#,                                                          // age
    ]

    /// The BEGIN line of a private key. How many dashes Vision sees varies.
    static let keyHeader = keyBoundary("BEGIN")
    static let keyFooter = keyBoundary("END")

    private static func keyBoundary(_ word: String) -> String {
        #"[-–—_]{0,12}\s{0,2}"# + word
            + #"\s+(?:[A-Z0-9]+\s+){0,3}PRIVATE\s*KEY(?:\s*BLOCK)?(?:\s{0,2}[-–—_]{1,12})?"#
    }

    private static let shortHost = #"([a-z][a-z0-9\-]*\d[a-z0-9\-]*|[a-z][a-z0-9\-]*-[a-z0-9\-]+)"#
    private static let domainName =
        #"(?<![A-Za-z0-9_.\-])(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,24}(?![A-Za-z0-9_\-(])"#

    // MARK: - Second looks

    private static func hasDigits(_ count: ClosedRange<Int>) -> Rule.Refine {
        { text, range in
            count.contains(text.substring(with: range).filter(\.isNumber).count) ? range : nil
        }
    }

    /// Vision sometimes sees spaces inside a long token. What follows one
    /// belongs to the token when it looks as random. In a short piece one capital says so.
    static func wholeToken(_ text: NSString, _ range: NSRange) -> NSRange {
        guard let gap = tokenGap else { return range }
        var end = NSMaxRange(range)
        for _ in 0..<8 {
            guard let next = gap.firstMatch(in: text as String, options: [.anchored],
                                            range: NSRange(location: end, length: text.length - end)),
                  case let piece = text.substring(with: next.range(at: 1)),
                  looksRandom(piece, capitals: piece.count < 8 ? 1 : 2) else { break }
            end = NSMaxRange(next.range)
        }
        return NSRange(location: range.location, length: end - range.location)
    }
    private static let tokenGap = try? NSRegularExpression(
        pattern: #"[ ./&]{1,3}([A-Za-z0-9_\-+/=]{3,}+)(?=$|[\s./&"'”’`,;)\]}\\])"#)

    /// A piece of a key rather than a word: letters and digits together, or
    /// `capitals` in the middle of it.
    static func looksRandom(_ piece: some StringProtocol, capitals: Int = 2) -> Bool {
        if piece.contains(where: \.isLetter), piece.contains(where: \.isNumber) { return true }
        var changes = 0
        var afterLowercase = false
        for character in piece {
            if afterLowercase, character.isUppercase { changes += 1 }
            afterLowercase = character.isLowercase
        }
        return changes >= capitals
    }

    /// Not the names that share a prefix with a token: `npm_configuration`.
    private static let serviceToken: Rule.Refine = { text, range in
        let whole = wholeToken(text, range)
        guard let body = text.substring(with: whole).split(separator: "_", maxSplits: 1).last,
              looksRandom(body) else { return nil }
        return whole
    }

    /// `jane@example. com`, but not the end of one sentence and the next.
    private static let commonDomain: Rule.Refine = { text, range in
        let suffix = text.substring(with: range).split(separator: " ").last ?? ""
        return domainSuffixes.contains(suffix.lowercased()) ? range : nil
    }

    private static let generated: Rule.Refine = { text, range in
        let whole = wholeToken(text, range)
        guard whole.length >= 20 else { return nil }
        // An SSH public key is made to be shown.
        func isKey(_ range: NSRange) -> Bool {
            let run = text.substring(with: range).filter { !$0.isWhitespace }
            return run.count >= 20 && isGenerated(run) && !run.contains("AAAA")
        }
        return isKey(range) || isKey(whole) ? whole : nil
    }

    /// Capitals, small letters and digits take turns, and hardly any of it is
    /// words: four small letters in a row are rare in a key and make up most of a
    /// name.
    static func isGenerated(_ run: some StringProtocol) -> Bool {
        var counts = [0, 0, 0]
        var pairs = 0, changes = 0, capitalPairs = 0, wordLetters = 0, smallLetters = 0
        var previous: Int?
        for character in run.unicodeScalars {
            let kind: Int?
            switch character {
            case "A"..."Z": kind = 0
            case "a"..."z": kind = 1
            case "0"..."9": kind = 2
            default: kind = nil
            }
            if let kind { counts[kind] += 1 }
            if let kind, let previous {
                pairs += 1
                if kind != previous { changes += 1 }
                if kind == 0, previous == 0 { capitalPairs += 1 }
            }
            smallLetters = kind == 1 ? smallLetters + 1 : 0
            if smallLetters == 4 { wordLetters += 4 } else if smallLetters > 4 { wordLetters += 1 }
            previous = kind
        }
        let length = counts.reduce(0, +)
        guard counts[0] >= 2, counts[1] >= 2, pairs > 0 else { return false }
        let turns = Double(changes) / Double(pairs), words = Double(wordLetters) / Double(length)
        // Vision likes to read a small letter as a capital, so a long key can have fewer turns.
        guard turns >= 0.35 && words <= 0.4 || length >= 32 && turns >= 0.25 && words <= 0.2 else { return false }
        // One in a thousand has no digit. So has a name, but hardly two capitals in a row.
        return counts[2] >= 1 || length >= 32 && capitalPairs >= 4
    }

    /// Vision takes a 0 for an O and a 1 for an l now and then.
    private static let misreadHex: Rule.Refine = { text, range in
        let run = text.substring(with: range)
        return run.contains(where: \.isNumber) && run.filter(\.isHexDigit).count * 10 >= run.count * 9 ? range : nil
    }

    /// A key with a space in it that isn't there, but not the even columns of a
    /// hex dump.
    private static let brokenHex: Rule.Refine = { text, range in
        let run = text.substring(with: range)
        let lengths = run.split(separator: " ").map(\.count)
        guard lengths.reduce(0, +) >= 32, Set(lengths).count > 1, run.contains(where: \.isLetter), run.contains(where: \.isNumber)
        else { return nil }
        return range
    }

    /// `sk-` starts plenty of names (sk-loading-spinner). A key has one long
    /// run of letters and digits in it.
    private static let secretKeyToken: Rule.Refine = { text, range in
        let runs = text.substring(with: range).dropFirst(3).split { $0 == "-" || $0 == "_" }
        guard runs.contains(where: { $0.count >= 16 && $0.contains(where: \.isNumber) }) else { return nil }
        return wholeToken(text, range)
    }

    /// Four numbers up to 255, unless the text says it is a version.
    private static let ipv4Address: Rule.Refine = { text, range in
        let address = text.substring(with: range).prefix { $0 != "/" }
        let numbers = address.split(separator: ".").map { part in
            part.reduce(0) { $0 * 10 + ($1.wholeNumberValue ?? 0) }
        }
        guard numbers.allSatisfy({ $0 <= 255 }) else { return nil }
        let start = max(0, range.location - 24)
        let before = text.substring(with: NSRange(location: start, length: range.location - start))
        let whole = NSRange(location: 0, length: (before as NSString).length)
        return versionLabel?.firstMatch(in: before, range: whole) == nil ? range : nil
    }
    private static let versionLabel = try? NSRegularExpression(
        pattern: #"(?:version|(?<![a-z])(?:v|ver|build|firmware|section|chapter)|§"#
            + #"|(?:Chrome|Chromium|CriOS|Edge?|EdgA|EdgiOS|OPR|Safari|Electron)/)["']?\s*[.:=]?\s*[("']{0,2}$"#,
        options: [.caseInsensitive])

    /// What the system accepts as an address. Two hexadecimal words around ::
    /// are more often names in code (`dead::beef`).
    private static let ipv6Address: Rule.Refine = { text, range in
        var candidate = text.substring(with: range)
        // The colon of the sentence around it.
        if candidate.hasSuffix(":"), !candidate.hasSuffix("::") { candidate.removeLast() }
        let address = String(candidate.prefix { $0 != "%" && $0 != "/" })
        let groups = address.split(separator: ":")
        let isPlausible = groups.count >= 3
            || address.contains(where: \.isNumber) && (address.hasPrefix("::") || groups.first?.count == 4)
        var parsed = in6_addr()
        guard isPlausible, inet_pton(AF_INET6, address, &parsed) == 1 else { return nil }
        return NSRange(location: range.location, length: (candidate as NSString).length)
    }

    /// Digits joined by dashes can be a date and time, as in a file name.
    private static let macAddress: Rule.Refine = { text, range in
        let value = text.substring(with: range)
        guard value.contains("-"), !value.contains(where: \.isLetter) else { return range }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        let isTimestamp = parts.count == 6 && (1...12).contains(parts[1]) && (1...31).contains(parts[2])
            && parts[3] < 24 && parts[4] < 60 && parts[5] < 60
        return isTimestamp ? nil : range
    }

    private static let withoutTrailingPunctuation: Rule.Refine = { text, range in
        let value = text.substring(with: range)
        let kept = value.reversed().drop { ".,;:!?)]}…".contains($0) }
        return NSRange(location: range.location, length: (String(kept.reversed()) as NSString).length)
    }

    /// `root@db01`, but not the package version in `react@18.2.0`.
    private static let accountOnHost: Rule.Refine = { text, range in
        let host = text.substring(with: range).split(separator: "@").last ?? ""
        guard host.first?.isNumber == true else { return range }
        var parsed = in_addr()
        return inet_pton(AF_INET, String(host), &parsed) == 1 ? range : nil
    }

    /// `db.example.com:5432`, but not the line number in `main.swift:42`.
    private static let hostAndPort: Rule.Refine = { text, range in
        let parts = text.substring(with: range).split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port),
              isDomain(String(parts[0])) else { return nil }
        return range
    }

    private static let domain: Rule.Refine = { text, range in
        isDomain(text.substring(with: range)) ? range : nil
    }

    private static func isDomain(_ name: String) -> Bool {
        let labels = name.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2, let suffix = labels.last, let written = name.split(separator: ".").last else {
            return false
        }
        // "It works.In fact": a sentence without its space.
        guard written.allSatisfy(\.isLowercase) || name == name.uppercased() else { return false }
        if labels[0] == "www" { return true }
        // com.example.app names an app.
        if labels.count > 2, ["com", "org", "net"].contains(labels[0]) { return false }
        guard labels[labels.count - 2].contains(where: \.isLetter) else { return false }
        return domainSuffixes.contains(suffix) || labels.count > 2 && ambiguousSuffixes.contains(suffix)
    }

    /// The common suffixes, and the names private networks use. Those that are
    /// file types first and foremost (.md, .sh, .py, .rs, .zip) are left out.
    private static let domainSuffixes: Set<String> = Set("""
        com net org edu gov mil int arpa info biz io ai dev cloud tech online site store shop blog page xyz top club \
        live news agency digital network systems solutions services software host website space works zone email \
        ae ar at au az ba bd be bg bh br ca ch cl cn co cr cy cz de dk dz ec ee eg es eu fi fr ge gh gr gt hk hr hu ie \
        il in iq ir it jo jp ke kr kw kz lb lk lt lu lv ly ma me mt mx my ng nl no np nz om pa pe ph pk pt qa ro ru sa \
        sd se sg si sk sv sy th tn tr tv tw tz ua ug uk us uy uz ve vn ye za \
        local internal corp lan home intranet localdomain test example invalid onion private
        """.split(separator: " ").map(String.init))

    /// Also everyday words in code and on a Mac: `user.id`, `Safari.app`.
    private static let ambiguousSuffixes: Set<String> = ["app", "id", "is", "to", "by", "so", "gg", "fm"]
}
