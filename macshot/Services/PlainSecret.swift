import Foundation

/// Secrets that don't look like one. A password someone made up is known only by
/// the words in front of it, and the same words also stand in front of types,
/// states, test results and prose. This tells them apart, for one string;
/// `SecretLabels` does it for a value in another line than its name.
nonisolated enum PlainSecret {

    // MARK: - Names

    /// What people call a password. Vision takes an O for a 0 now and then.
    static let password = #"(?:pass(?:w[o0]rd|phrase|c[o0]de|wd)|(?<![a-z])pass[ _\-](?:word|phrase|code))"#

    /// What they call a generated one, `API_KEY` read as `APl_KEY` included.
    static let key = #"(?:secret|t[o0]ken|(?:ap[il1|]|app|access|account|private|secret|encryption|signing|master|auth)[_\- ]?key)"#

    /// Whose it is, in `DBPASS` and "Wi-Fi pass:". Alone, "pass" is just as often
    /// a step, a ticket or the result of a test.
    private static let owner = "(?:admin|api|app|auth|basic|bind|ca|cert|client|database|db|default|dev|docker|e?mail|git|guest|"
        + "host|http|imap|key|keystore|ldap|login|master|mongo|my|mysql|new|old|p12|pfx|pg|postgres|prod|proxy|rabbitmq|redis|"
        + "registry|root|server|service|s?ftp|smtp|sql|ssh|ssl|staging|store|sudo|svc|sys|system|temp|tls|trust|truststore|"
        + "user|vpn|web|wi-?fi|wlan)"

    /// With what can follow it: `SecretString`, `password_confirmation`. The owner is
    /// looked for behind a "pass", or every word would be compared with all of them.
    private static let name = "(?:(?:" + password + "|" + key
        + #")(?:[_\-]?(?:confirm(?:ation)?|repeat|again|value|string|plain(?:text)?|hash|\d{1,2})(?![a-z]))?"#
        + "|" + password + #"s(?=["'”’]?\s*[:=])"#
        + "|(?:pass|pw)(?<=(?:^|[^a-z])" + owner + #"?(?:pass|pw))|pwd(?=["']?\s*[:=]\s*["']?[^/~\s])"#
        + #"|sess(?:ion)?[_\-]?id|auth(?:(?<=["']auth)(?=["'])|(?<=_auth)(?=\s*=)))"#

    /// Everything between quotes or brackets, or one word. The quotes of JSON
    /// inside a string have a backslash each, and so has a quote that is part of
    /// a value.
    private static let value = #"(?:\\{1,3}["'](?:(?!\\{1,3}["'])[^\n])++(?:\\{1,3}["'])?|["“”„](?:\\.|[^"“”\\\n])++["“”]?"#
        + #"|['‘’](?:\\.|[^'‘’\\\n])++['‘’]?|`[^`\n]++`?|[{\[][^{}\[\]\n]*+[}\]]\S*|\$\([^()\n]++\)\S*|\S+)"#

    // MARK: - Patterns

    /// `name: value`, `name = value`, `"name": "value"`, `name: Type = value`.
    static let assignment = name + #"[\\"'”’]{0,3}\s*(?:=>|:=|={1,3}|[:：])\s*"# + value + #"(?:\s*=\s*"# + value + ")?"

    /// "The password for staging is hunter2", "Password (root): hunter2"
    static let statement: String = {
        let qualifier = #"(?:\s*\([^)\n]{1,30}\)|\s+(?:for|to|of|on)(?:\s+[^\s:=]+){1,4}?)"#
        return "(?:" + password + #"|(?<![a-z])(?:pass|pw))(?:"# + qualifier + #"?\s+(?:is|was)\s*:?|"# + qualifier + #"\s*[:=])\s*("#
            + value + ")"
    }()

    /// `user jane password hunter2`, `ALTER USER jane WITH PASSWORD 'hunter2'`,
    /// "Password – hunter2"
    static let follower = #"(?<![\w/.\-])pass(?:w[o0]rd|phrase|c[o0]de)\s+(?:[–—→|\-]\s+)?("#
        + value + ")"

    /// `API_KEY k3y-9f22`, its equals sign lost.
    static let keyFollower = key + #"\s+(?:[–—→|\-]\s+)?(\S+)"#

    /// `machine api.test login jane password hunter2` in a .netrc, `requirepass`
    /// in the settings of Redis, `IDENTIFIED BY` in SQL: always followed by one.
    static let directive = #"(?:\bmachine\s+\S+\s+login\s+\S+\s+password|\bdefault\s+login\s+\S+\s+password"#
        + #"|(?<![\w/.\-])(?:requirepass|masterauth|(?-i:IDENTIFIED\s+BY)|identified\s+by(?=\s+["'])))\s+("# + value + ")"

    /// `--password hunter2`, `-storepass hunter2`, `"--api-key", "hunter2"`
    static let option = #"(?<![\w\-])--?(?:[a-z0-9]+[\-_])*(?:"# + password + "|" + key
        + #"|bearer|(?!by|com)[a-z0-9]*pass)(?:["'],?)?\s+("# + value + ")"

    /// Commands that take a password after a short option. The same letter means
    /// something else to others: -p is a port for ssh. After a space, mysql
    /// takes it for the question to ask for one. Vision likes to read "mysal".
    static let shortOption = #"\b(?:(?:mys[a-z]l|mariadb)[\w\-]*\b[^\n]{0,300}?\s(?-i:-p)"#
        + #"|(?:sshpass|(?:docker|podman|nerdctl|helm|oras|skopeo|buildah|oc|az)\b[^\n]{0,80}?\blogin|mongo[a-z]*|7z[ar]?)\b"#
        + #"[^\n]{0,300}?\s(?-i:-p)\s*|redis-cli\b[^\n]{0,300}?\s(?-i:-a)\s*|ldap[a-z]+\b[^\n]{0,300}?\s(?-i:-w)\s*"#
        + #"|(?:un)?zip\b[^\n]{0,300}?\s(?-i:-P)\s*|security\s+import\b[^\n]{0,300}?\s(?-i:-P)\s*"#
        + #"|security\s+(?!import)[a-z\-]+\b[^\n]{0,300}?\s(?-i:-[pkw])\s*)("# + value + ")"

    /// `<password>hunter2</password>`
    static let element = #"<[\w.:\-]*(?:"# + password + "|" + key + #"|(?<![a-z])pass)(?:\s[^<>\n]{0,200})?>([^<>\n]+)</"#

    /// `{"name": "DB_PASSWORD", "value": "hunter2"}`, `name="password" value="hunter2"`
    static let pair = #"["'][\w.\- ]*(?:"# + password + "|" + key + #"|[_.]pass)["'],?\s*(?:[\w\-]+=["'][^"'\n]*["']\s*){0,4}"#
        + #"["']?value["']?\s*[:=]\s*("# + value + ")"

    /// "Credentials: jane / hunter2"
    static let account = #"\b(?:creds?|credentials?|logins?)\s*[:=]\s*((?![~.]|[a-z]+://)[^\s:/"',]+\s?[:/]\s?[^\s"',]+)"#

    /// "PIN: 4829", `otp = 482913`
    static let pin = #"(?<![a-z])(?:pin|otp)(?:[ _\-]?(?:code|number))?["'”’]?\s*(?:[:=]|\s(?:is|was)\s)\s*["'“‘]?(\d{4,8})(?![\d.])"#

    /// `${DB_PASSWORD}`, `${{ secrets.TOKEN }}`, `$(vault read …)`, `<your password>`:
    /// where to get it, or what to put there.
    private static let reference = regex(
        #"^["']?(?:\$(?:\((?!\s*(?:echo|printf)\b)|\{\{?\s*[\w.\-]+\s*\})|<[^<>]*(?:your|pass|token|secret|key|value)[^<>]*>)"#)

    // MARK: - Second looks

    /// All of `name: value`, or nil when what follows the name is no secret.
    static func assigned(_ text: NSString, _ range: NSRange) -> NSRange? {
        let match = text.substring(with: range)
        guard let sign = match.firstIndex(where: { ":=：".contains($0) }) else { return range }
        let name = match[..<sign].filter(\.isLetter).lowercased()
        let value = match[sign...].drop { ":=：>".contains($0) || $0.isWhitespace }
        let after = lineEnd(text, from: NSMaxRange(range))
        guard !isNoValue(value, before: after), !matches(value + after, reference) else { return nil }
        // "Passwords: 1,204"
        if name.hasSuffix("s"), !name.hasSuffix("pass"), value.allSatisfy({ $0.isNumber || ",.".contains($0) }) { return nil }
        if name == "pass" || name == "auth" {
            let before = lineStart(text, upTo: range.location)
            guard !isCount(value), name == "auth" || match[sign] == "=" || before.last.map("_.\"'“‘".contains) == true
                    || isPassword(value, name: match.prefix(4), before: before, after: after) else { return nil }
        }
        // The first word of a password with spaces has no quotes to say that
        // more follows, but a key is random.
        var end = NSMaxRange(range)
        let lastWord = value.split { $0.isWhitespace || "=:\"'“”".contains($0) }.last ?? ""
        if lastWord.count >= 12, SensitiveTextDetector.looksRandom(lastWord) {
            end = NSMaxRange(SensitiveTextDetector.wholeToken(text, range))
        }
        if name.hasPrefix("pass") && name != "passcode" || ["pass", "pwd", "pw"].contains(where: name.hasSuffix) {
            let isCommand = match[sign...].hasPrefix("=" + value)
            end = max(end, NSMaxRange(range) + restOfPassword(after, first: value, isPhrase: name == "passphrase", inCommand: isCommand))
        }
        return NSRange(location: range.location, length: end - range.location)
    }

    /// The value in "the password is …", unless that says how it has to be.
    static func stated(_ text: NSString, _ range: NSRange) -> NSRange? {
        let value = Substring(text.substring(with: range))
        let after = lineEnd(text, from: NSMaxRange(range))
        // `Password for 'https://jane@db1': `, as git asks for one.
        guard !isNoValue(value, before: after), !value.hasPrefix("//"), !matches(value + after, reference) else { return nil }
        if isQuoted(value) { return range }
        // The words of a sentence have no digits, signs or capitals.
        func stands(_ word: Substring) -> Bool {
            hasDigitOrSign(word) || word.first?.isUppercase == true && !isState(word)
        }
        let isExplicit = lineStart(text, upTo: range.location).trimmingCharacters(in: .whitespaces).last.map(":=".contains) == true
        guard isExplicit && !isState(value) || looksChosen(value) || value.first?.isUppercase == true && stands(value) else { return nil }
        let rest = restOfPassword(after, first: value, while: { isExplicit || stands($0) })
        return NSRange(location: range.location, length: range.length + rest)
    }

    /// The word right after "password", which in most texts is just the next word.
    static func following(_ text: NSString, _ range: NSRange) -> NSRange? {
        let value = Substring(text.substring(with: range))
        guard !isNoValue(value) else { return nil }
        if value.first.map("\"'“‘`".contains) == true { return range }
        return value.contains(where: \.isNumber) && looksChosen(value) && !matches(value, technicalTerm) ? range : nil
    }

    static func followingKey(_ text: NSString, _ range: NSRange) -> NSRange? {
        let value = Substring(text.substring(with: range))
        let core = plain(value)
        guard core.count >= 8, core.contains(where: \.isLetter), core.contains(where: \.isNumber),
              !matches(value, technicalTerm), !matches(value, boundary) else { return nil }
        return range
    }

    /// What follows an option in a command, but not in a sentence about it or in
    /// the command's own help.
    static func argument(_ text: NSString, _ range: NSRange) -> NSRange? {
        let value = Substring(text.substring(with: range))
        let word = plain(value)
        let option = lineStart(text, upTo: range.location).split { !$0.isLetter && !$0.isNumber }.last?.lowercased()
        guard let first = value.first, let last = value.last, !"<[{(|-".contains(first), last != "]", word != option,
              !isNoValue(value), !fillers.contains(word), !matches(value, placeholder) else { return nil }
        return range
    }

    static func directed(_ text: NSString, _ range: NSRange) -> NSRange? {
        let value = text.substring(with: range)
        return isNoValue(value) || fillers.contains(plain(value)) || matches(value, reference) ? nil : range
    }

    static func written(_ text: NSString, _ range: NSRange) -> NSRange? {
        isNoValue(text.substring(with: range)) ? nil : range
    }

    /// A name and a password, not a time or a pair of numbers.
    static func accountWithPassword(_ text: NSString, _ range: NSRange) -> NSRange? {
        text.substring(with: range).contains(where: \.isLetter) ? range : nil
    }

    // MARK: - Values

    /// A type, `null`, `true`, an opening bracket, `••••` or a button: a name in code,
    /// in a table of settings or on a form, without its value. `after` is the rest
    /// of the line.
    static func isNoValue(_ value: some StringProtocol, before after: String = "") -> Bool {
        let core = plain(value)
        // `password: { type: String }`
        guard core.range(of: #"^type["']?\s*:"#, options: .regularExpression) == nil else { return true }
        let head = core.prefix { $0.isLetter || $0 == "_" }
        guard noValues.contains(String(head)) else {
            return core.isEmpty || isState(core) && !core.contains(where: \.isWhitespace) && !after.contains { $0.isLetter || $0.isNumber }
        }
        let rest = core[head.endIndex...]
        // `password: String? = "…"`: what follows the type is the value.
        if let sign = rest.range(of: #"^(?:[\[(<][^=]*)?[\])>?!\s]*=\s*"#, options: .regularExpression) {
            return isNoValue(rest[sign.upperBound...], before: after)
        }
        // `Data("…")` has one in it, `Optional[str]` hasn't.
        return rest.first.map { "[(<?!".contains($0) && !rest.contains { "\"'“‘`".contains($0) } } ?? true
    }

    /// Not a word of a language: a digit or a sign between its letters. A number
    /// counts from four digits on; dates, times and versions never do.
    static func looksChosen(_ word: some StringProtocol) -> Bool {
        let core = word.trimmingCharacters(in: decoration)
        guard core.count >= 4 else { return false }
        return core.allSatisfy(\.isNumber)
            || hasDigitOrSign(core) && core.contains { $0.isLetter || "@$!%^&*~#".contains($0) }
    }

    static func hasDigitOrSign(_ word: some StringProtocol) -> Bool {
        word.contains { $0.isNumber || "@$!%^&*~#+=".contains($0) }
    }

    /// What a button, a note or a column of types says beside "Password".
    static func isState(_ text: some StringProtocol) -> Bool {
        let core = plain(text)
        let first = String(core.prefix { !$0.isWhitespace })
        return states.contains(core) || noValues.contains(core) || actions.contains(first)
    }

    static func isType(_ text: some StringProtocol) -> Bool { noValues.contains(plain(text)) }

    /// What stands beside a password without a colon: a setting or a button of its own.
    static func isNeighbor(_ text: some StringProtocol) -> Bool {
        neighbors.contains(plain(text).prefix { !$0.isWhitespace }.description)
    }

    private static func isQuoted(_ text: some StringProtocol) -> Bool {
        text.first.map("\"'“”„‘’`\\{[".contains) == true || text.last.map("\"'“”‘’`".contains) == true
    }

    /// How much of `after`, the rest of the line, still belongs to a password
    /// whose first word is `first`. A comment, the next setting or option and the
    /// end of a sentence end it, and many words are a sentence themselves.
    private static func restOfPassword(_ after: String, first: Substring, isPhrase: Bool = false, inCommand: Bool = false,
                                       while belongs: (Substring) -> Bool = { _ in true }) -> Int {
        guard !isQuoted(first), isPhrase || first.last.map(",;)]}".contains) == false else { return 0 }
        var words = 1, end = after.startIndex
        while let start = after[end...].firstIndex(where: { !$0.isWhitespace }), start > end {
            let next = after[start...].firstIndex(where: \.isWhitespace) ?? after.endIndex
            let word = after[start..<next]
            guard belongs(word), !matches(word, boundary), !(inCommand && words == 1 && commands.contains(String(word))) else { break }
            words += 1
            guard words <= (isPhrase ? 24 : 8) else { return 0 }
            end = next
            if !isPhrase, word.last.map(",;".contains) == true { break }
        }
        return after[..<end].utf16.count
    }

    // MARK: - Words

    /// Whether the value of "pass:" is a password. In the output of tests the name
    /// is in capitals, so then the value has to look like one.
    private static func isPassword(_ value: Substring, name: Substring, before: String, after: String) -> Bool {
        if isQuoted(value) { return true }
        if matches(value + after, testResult) { return false }
        if looksChosen(value) || matches(before, accountName) { return true }
        return name != "PASS" && before.trimmingCharacters(in: .whitespaces).last.map(",;|/{[(*•>-".contains) ?? true
    }

    /// A counter: `pass: 3`, `http_auth=1`.
    private static func isCount(_ value: Substring) -> Bool {
        let core = plain(value)
        return core.count <= 3 && core.allSatisfy(\.isNumber)
    }

    private static func plain(_ text: some StringProtocol) -> String {
        text.trimmingCharacters(in: decoration).lowercased()
    }

    private static let decoration = CharacterSet(charactersIn: "\"'`“”„‘’()[]{}<>|,;:?!.…\\-*•●·").union(.whitespaces)

    private static func words(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// Types, and the values that stand for none.
    private static let noValues = words("""
        string str text char varchar nvarchar character bool boolean int integer uint number float double decimal object array
        list dict map any data bytes byte uuid uri url optional union secretstr securestring void null nil none undefined undef
        true false yes no on off
        """)

    /// What is said about a password instead of the password itself.
    private static let states = words("""
        required optional enabled disabled active inactive missing invalid incorrect wrong expired revoked changed unchanged set bearer
        unset empty blank unknown masked redacted never always
        """)

    /// How buttons and notes beside a password start.
    private static let actions = words("""
        add allow apply at back cancel case change close connect continue copy create created delete deny done edit encrypted
        enter expires fair forgot generate good hashed help hidden hide join just last learn least log minimum more must next not
        now ok protected regenerate remove reset reveal revoke rotate save saved see send set should show sign stored strong submit too
        today unlock update updated use valid view visible weak yesterday
        """)

    private static let neighbors = words("""
        automatic automatically choose confirm default development immediately keychain log login logout open preview proceed
        production register retry select skip staging start stop verify
        """)

    /// The next word of a sentence or a help text after the name of an option.
    private static let fillers = words("""
        a an and are as at be before but by can does file flag flags for from has if in instead into is it may must name not of
        only option options or parameter argument arguments path pipe setting should so switch that the then this to value was
        when which will with without word you your strings
        """)

    /// `PASSWORD=hunter2 node server.js`: a command follows its settings.
    private static let commands = words("""
        ansible ansible-playbook aws az bash bun bundle cargo cat curl deno docker dotnet echo env gcloud gh git go gradle helm
        java kubectl make mongosh mvn mysql mysqldump nerdctl node npm npx php pg_dump pg_restore pip pnpm podman psql python
        python3 rails redis-cli rsync ruby sh ssh sudo swift terraform vault wget xcodebuild yarn zsh
        """)

    /// What a word starts with that no longer belongs to a value with spaces: a
    /// comment, a separator, `name:`, `name=`, an option, a path, an address.
    private static let boundary = regex(
        #"^(?:#$|//|/\*|<!--|[|│;•·→—–]|&&|["']?[a-z_][\w.\-]*["']?[:=]|--?[a-z]|(?:~|\.{0,2})/[\w.]|[a-z]+://)"#)
    private static let accountName = regex(
        "(?:(?<![a-z])" + owner + #"|\b(?:user(?:name)?|login|e-?mail|account|name|uid)["']?\s*[:=].*)\s*$"#)
    private static let testResult = regex(#"test|spec|\(\d+(?:[.,]\d+)?\s*m?s(?:ec|econds?)?\)"#)
    /// `$PASSWORD`, `$(…)`, `%s`, TOKEN, `id=npm,src=…` and `8080:80`.
    private static let placeholder = regex(
        #"^(?:"?\$(?:[({]|\w+"?$)|"?%(?:[sd@]|\w+%)"?$|["']?(?-i:[A-Z_]*(?:PASS|TOKEN|SECRET|KEY|VALUE|STRING|TEXT|FILE|PATH|NAME)[A-Z_]*)\W*$"#
            + #"|["']?(?:id|type|src|from)=|[\d.]+:[\d:.]+$)"#)
    private static let technicalTerm = regex(
        #"^\W*(?:sha-?\d+|md[45]|utf-?\d+|oauth-?\d?|base-?\d+|aes-?\d+|argon2\w*|pbkdf2|id_\w+|\d+(?:st|nd|rd|th|x|px|pt|ms|s|min|h|d))\W*$"#)

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func matches(_ text: some StringProtocol, _ regex: NSRegularExpression?) -> Bool {
        let text = String(text)
        return regex?.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// The text of the same line before and after a place, as much as matters.
    private static func lineStart(_ text: NSString, upTo end: Int) -> String {
        let start = max(0, end - 200)
        let part = text.substring(with: NSRange(location: start, length: end - start))
        return String(part.reversed().prefix { !$0.isNewline }.reversed())
    }

    private static func lineEnd(_ text: NSString, from start: Int) -> String {
        let part = text.substring(with: NSRange(location: start, length: min(400, text.length - start)))
        return String(part.prefix { !$0.isNewline })
    }
}
