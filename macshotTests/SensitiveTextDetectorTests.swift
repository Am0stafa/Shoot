import XCTest

/// The rule set behind automatic redaction. Every table names the exact text to
/// cover: too little leaves part of a secret visible, too much hides content.
///
/// Tokens are put together here instead of written out, so that no secret
/// scanner mistakes this file for a leak.
final class SensitiveTextDetectorTests: XCTestCase {
    private typealias Kind = SensitiveTextDetector.Kind
    private typealias Line = SensitiveTextDetector.Line

    private let everything = SensitiveTextDetector(kinds: Set(Kind.allCases))

    /// Random-looking letters and digits, the same on every run.
    private func random(_ count: Int, seed: UInt64 = 7,
                        from alphabet: String = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789") -> String {
        var generator = SeededGenerator(seed: seed)
        return String((0..<count).map { _ in alphabet.randomElement(using: &generator)! })
    }

    private func covered(_ text: String, _ kinds: Set<Kind> = SensitiveTextDetector.defaultKinds) -> [String] {
        SensitiveTextDetector.covering(SensitiveTextDetector(kinds: kinds).matches(in: text)).map { String(text[$0.range]) }
    }

    private func assertCovered(_ expected: String, in text: String, as kind: Kind,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(covered(text, [kind]), [expected], "\(kind) in \"\(text)\"", file: file, line: line)
    }

    private func assertNothing(in text: String, _ kinds: Set<Kind> = SensitiveTextDetector.defaultKinds,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(covered(text, kinds), [], "covered in \"\(text)\"", file: file, line: line)
    }

    // MARK: - Secrets

    func testTokensWithAKnownPrefixAreCoveredWhole() {
        let tokens = [
            "ghp_" + random(36), "gho_" + random(36), "ghs_" + random(36), "github_" + "pat_" + random(22) + "_" + random(59),
            "glpat-" + random(20), "glrt-" + random(20),
            "xoxb-" + "123456789012-" + random(24), "xoxp-" + "1234-" + random(24), "xapp-1-" + random(30),
            "hooks.slack.com/services/T" + random(8) + "/B" + random(8) + "/" + random(24),
            "sk_" + "live_" + random(24), "rk_" + "test_" + random(24), "whsec_" + random(32),
            "sk-" + random(48), "sk-proj-" + random(24) + "_" + random(24) + "-" + random(12),
            "sk-ant-" + "api03-" + random(30) + "-" + random(40),
            "AIza" + random(35), "GOCSPX-" + random(28), "ya29." + random(60),
            "npm_" + random(36), "pypi-Ag" + random(60), "hf_" + random(34),
            "SG." + random(22) + "." + random(43), "dop_v1_" + random(64, from: "0123456789abcdef"),
        ]
        for token in tokens {
            assertCovered(token, in: "use \(token) for this", as: .serviceToken)
            assertCovered(token, in: "\"\(token)\",", as: .serviceToken)
        }
    }

    /// Vision reads I and l alike, and sometimes sees a space inside a token.
    func testMisreadTokensAreStillCoveredWhole() {
        let body = random(20)
        for token in ["gIpat-" + body, "g1pat-" + body, "sk_" + "Iive_" + body, "sk_" + "l1ve_" + body,
                      "gIthub_" + "pat_" + body, "Alza" + random(35)] {
            assertCovered(token, in: token, as: .serviceToken)
        }
        let split = "ghp_" + random(12) + " " + random(14, seed: 3) + " " + random(10, seed: 5)
        assertCovered(split, in: split + " is the token", as: .serviceToken)
        assertCovered("ghp " + random(36), in: "ghp " + random(36), as: .serviceToken)
        assertCovered("AKlA" + "IOSFODNN7EXAMPLE", in: "AKlA" + "IOSFODNN7EXAMPLE", as: .awsKey)
    }

    /// How Vision read pages of tokens at the sizes of a terminal: a lost letter,
    /// a sign read as a space or a letter, a space where there is none.
    func testSecretsAreCoveredHoweverVisionReadsThem() {
        let body = random(24), key = random(40, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789+/")
        for token in ["sk_" + "ive_" + body, "sk_" + "live " + body, "sk " + "Live " + body, "pk" + "_test" + body] {
            assertCovered(token, in: "stripe \(token)", as: .serviceToken)
        }
        let halves = random(18) + " " + random(19, seed: 3)
        assertCovered("SECRET_ACCESS_KEY=\(halves)".replacingOccurrences(of: "SECRET_", with: ""),
                      in: "AWS_SECRET_ACCESS_KEY=\(halves) # prod", as: .secretAssignment)
        for id in ["AK" + "IA" + random(15, from: "ABCDEFGHJKMNPQRSTUVWXYZ"), "AK" + "IA" + "L4ETEAKFWM6ZH"] {
            assertCovered(id, in: "aws_access_key_id = \(id)", as: .awsKey)
        }
        for address in ["postgres:app:hunter2x", "postgres: app:hunter2x", "postgres:/lapp:hunter2x"] {
            XCTAssertTrue(covered("DATABASE_URL=\(address)@db/main", [.secretAssignment]).joined().contains("hunter2x"), address)
        }
        assertCovered("app: hunter2x", in: "postgres://app: hunter2x@db/main", as: .secretAssignment)
        for address in ["jane. doe@example.com", "jane.doe@example. com", "jane. doe@example. com"] {
            assertCovered(address, in: "Contact \(address) for access", as: .email)
        }
        // A key without its =, and a prefix read as something else.
        for text in ["AWS SECRET_ACCESS KEY \(key)", "GITHUB TOKEN phD_\(random(36))", "ID \(random(13))|\(random(18))"] {
            let secret = text.split(separator: " ").last.map(String.init) ?? ""
            assertCovered(secret, in: text, as: .randomString)
        }
    }

    func testLongRandomStringsNeedNoPrefix() {
        for (text, expected) in [
            ("id \(random(32)) created", random(32)),
            ("https://docs.example.com/d/\(random(44))/edit", random(44)),
            ("\"integrity\": \"\(random(43))=\"", random(43) + "="),
            ("\(random(18)) \(random(14, seed: 3)) created", random(18) + " " + random(14, seed: 3)),
        ] {
            assertCovered(expected, in: text, as: .randomString)
        }
        // Of a thousand, at the length of the shortest tokens and of most.
        for (count, missed) in [(20, 100), (32, 50), (40, 25)] {
            let visible = (0..<1000).filter { !SensitiveTextDetector.isGenerated(random(count, seed: $0)) }.count
            XCTAssertLessThan(visible, missed, "\(count) characters")
        }
    }

    func testNamesPathsAndNumbersAreNotRandomStrings() {
        for text in [
            "performKeyEquivalentWithEvent2", "VNRecognizeTextRequestRevision3", "AVURLAssetPreferPreciseDurationAndTimingKey",
            "MACSHOT_PRODUCT_NAME_V2", "kCVPixelBufferIOSurfaceOpenGLESFBOCompatibilityKey", "NSBitmapImageRep NSViewController",
            "/Users/jane/Developer/Projects/Shoot42/Sources", "IMG_20240101_120000_Bokeh.jpg", "r2-redaction-22-12-26",
            "550e8400-e29b-41d4-a716-446655440000", "550E8400-E29B-41D4-A716-446655440000", "2026-12-22T10-00-01Z_backup",
            "arm64-apple-macosx12.3-simulator", "--with-a-long-option-name=3", "node_modules/@babel/plugin-transform-runtime",
            "feature/JIRA-1234-Fix-The-Crash-On-Launch", "a1b2c3d4 e5f6a7b8 c9d0e1f2 a3b4c5d6", "11111111112222222222",
            "Contact us. Then write to support", "root@db01. Then restart it",
        ] {
            assertNothing(in: text, [.randomString, .serviceToken, .awsKey, .email])
        }
    }

    func testNamesThatOnlyShareAPrefixWithATokenStayVisible() {
        for text in ["sk-loading-spinner-container", "sk-circle-fade-dot-12", "npm_config_registry", "npm_lifecycle_event",
                     "hf_transfer", "hf_hub_download", "pypi-publish-action", "gh-pages", "ghost", "xoxo", "sk_test_mode",
                     "whsec_", "glpat-", "risk-assessment-for-the-whole-organization", "desk-lamp-with-a-long-name-2026"] {
            assertNothing(in: text)
        }
    }

    func testJSONWebTokensAreCoveredWhole() {
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString()
        let payload = Data(#"{"sub":"1234567890","name":"Jane"}"#.utf8).base64EncodedString().trimmingCharacters(in: ["="])
        let token = "\(header).\(payload).\(random(43))"
        assertCovered(token, in: "token \(token) expired", as: .jwt)
        assertCovered(header, in: header, as: .jwt)  // cut off after the first part
        let split = "\(header). \(payload) .\(random(43))"
        assertCovered(split, in: split, as: .jwt)
        assertNothing(in: "eyJ is how they start", [.jwt])
    }

    func testAssignmentsAreCoveredFromTheNameToTheEndOfTheValue() {
        for (text, expected) in [
            ("password: hunter2", "password: hunter2"),
            (#""password": "correct horse battery","#, #"password": "correct horse battery""#),
            ("passphrase = 'two words' # note", "passphrase = 'two words'"),
            ("DB_PASS=hunter2", "PASS=hunter2"),
            (#"let apiKey: String = "abc def""#, #"apiKey: String = "abc def""#),
            (#":token => "abc""#, #"token => "abc""#),
            ("API key: XYZ-123", "API key: XYZ-123"),
            ("client_secret=abc&x=1 next", "secret=abc&x=1"),
            ("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7", "ACCESS_KEY=wJalrXUtnFEMI/K7"),
            ("AccountKey=abc==;", "AccountKey=abc==;"),
            ("JSESSIONID=0A1B2C", "SESSIONID=0A1B2C"),
            (#"{"auth": "dXNlcjpwYXNz"}"#, #"auth": "dXNlcjpwYXNz""#),
            ("Cookie: session=abc; csrftoken=def", "Cookie: session=abc; csrftoken=def"),
        ] {
            assertCovered(expected, in: text, as: .secretAssignment)
        }
    }

    func testCredentialsInAddressesAndCommandsAreCoveredWithoutTheRest() {
        for (text, expected) in [
            ("postgres://admin:hunter2@db/app", "admin:hunter2"),
            ("redis://:hunter2@cache:6379", ":hunter2"),
            ("mongodb://u:p@ss@host/x", "u:p@ss"),
            ("curl -u admin:hunter2 https://api.test/", "admin:hunter2"),
            ("curl -s --user 'admin:hunter2' api.test", "admin:hunter2"),
        ] {
            assertCovered(expected, in: text, as: .secretAssignment)
        }
        assertNothing(in: "docker run -u 1000:1000 image")
        assertNothing(in: "https://example.com:8080/path?x=1")
        assertCovered("Authorization: Basic dXNlcjpwYXNz", in: "Authorization: Basic dXNlcjpwYXNz", as: .bearer)
    }

    func testAKeyBlockInOneStringIsCoveredWhole() {
        let key = (["-----BEGIN RSA PRI" + "VATE KEY-----"] + (1...3).map { random(64, seed: $0) }
                   + ["-----END RSA PRI" + "VATE KEY-----"]).joined(separator: "\n")
        assertCovered(key, in: "before\n\(key)\nafter", as: .privateKey)
        let withoutEnd = key.components(separatedBy: "\n").dropLast().joined(separator: "\n")
        assertCovered(withoutEnd, in: "\(withoutEnd)\n$ ls", as: .privateKey)
        assertNothing(in: "-----BEGIN PUBLIC KEY-----")
        assertNothing(in: "How to begin with private keys")
    }

    // MARK: - Personal

    func testPhoneNumbersWithACountryCodeAreDetected() {
        for number in ["+20 2 2794 9000", "+44 20 7946 0958", "+49-30-901820", "+33 1 23 45 67 89", "+971 4 123 4567"] {
            assertCovered(number, in: "Call \(number) today", as: .phone)
        }
        for text in ["+12 more", "+1.5", "UTC+02:00", "+100 200", "C++20 2026"] {
            assertNothing(in: text, [.phone])
        }
    }

    // MARK: - Network

    func testAddressesAreCoveredButVersionsAreNot() {
        for (text, expected) in [
            ("http://10.0.0.5:8080/", "10.0.0.5"), ("nmap -oN scans/10.0.0.5", "10.0.0.5"),
            ("Connected to 10.0.0.1.", "10.0.0.1"), ("route 192.168.1.0/24 via en0", "192.168.1.0/24"),
            ("root@172.16.0.9's password", "172.16.0.9"),
        ] {
            assertCovered(expected, in: text, as: .ipv4)
        }
        for text in ["v1.2.3.4", "Version 1.2.3.4", #""version": "1.2.3.4""#, "AssemblyVersion(\"1.2.3.4\")",
                     "Chrome/120.0.0.0 Safari/537.36", "1.3.6.1.4.1.311", "§ 1.2.3.4", "Section 1.2.3.4",
                     "300.1.2.3", "10.0.19045.3803", "macshot 4.2.1"] {
            assertNothing(in: text, [.ipv4])
        }
    }

    func testIPv6AddressesAreToldFromTimesAndCode() {
        for (text, expected) in [
            ("2001:0db8:85a3:0000:0000:8a2e:0370:7334", "2001:0db8:85a3:0000:0000:8a2e:0370:7334"),
            ("inet6 fe80::1%en0 prefixlen 64", "fe80::1%en0"), ("[2001:db8::1]:443", "2001:db8::1"),
            ("2001:db8::/32", "2001:db8::/32"), ("::ffff:192.0.2.1", "::ffff:192.0.2.1"),
            ("listening on ::1: ready", "::1"),
        ] {
            assertCovered(expected, in: text, as: .ipv6)
        }
        for text in ["std::vector<int>", "Foo::Bar::Baz", "dead::beef", "a::b", "::", "12:30:45", "9:41", "00:01:02:03",
                     "C::D::E", "AA:BB:CC:DD:EE:FF:00:11:22:33:44:55"] {
            assertNothing(in: text, [.ipv6])
        }
    }

    func testMACAddressesAreToldFromFingerprintsAndTimes() {
        assertCovered("00:1A:2b:3C:4D:5E", in: "ether 00:1A:2b:3C:4D:5E", as: .macAddress)
        assertCovered("00-1a-2b-3c-4d-5e", in: "Physical Address: 00-1a-2b-3c-4d-5e", as: .macAddress)
        for text in ["AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99", "2026-12-22-10-30-45", "26-12-22-10-30-45",
                     "00:1A-2B:3C:4D:5E", "12:30:45"] {
            assertNothing(in: text, [.macAddress])
        }
    }

    // MARK: - Technical identifiers

    func testTechnicalIdentifiersAreOffUnlessAskedFor() {
        for text in ["https://example.com/path", "example.com", "root@db01", "ssh prod-api-1", "db.example.com:5432"] {
            assertNothing(in: text)
            XCTAssertEqual(covered(text, Set(Kind.allCases)).count, 1, "\(text) is not covered when they are on")
        }
        XCTAssertEqual(Set(Kind.allCases.filter { !$0.isOnByDefault }), [.url, .host, .domain])
    }

    func testAddressesStopWhereTheSentenceGoesOn() {
        assertCovered("https://example.com/a?b=c", in: "See https://example.com/a?b=c.", as: .url)
        assertCovered("https://example.com/x", in: "(https://example.com/x)", as: .url)
        assertCovered("www.example.com", in: "www.example.com, please", as: .url)
        assertCovered("db.example.com:5432", in: "to db.example.com:5432 now", as: .host)
        assertCovered("prod-api-1", in: "ssh -i key.pem ubuntu@prod-api-1".replacingOccurrences(of: "ubuntu@", with: ""), as: .host)
        assertCovered("prod-api-1", in: "scp dump.sql prod-api-1:/tmp", as: .host)
        assertNothing(in: "npm install react@18.2.0", [.host])
    }

    func testFileNamesAndCodeAreNotDomains() {
        for name in ["example.com", "sub.example.co.uk", "macbook.local", "db.internal", "EXAMPLE.COM", "my-site.netlify.app"] {
            assertCovered(name, in: "on \(name) now", as: .domain)
        }
        for text in ["main.swift", "main.swift:42", "README.md", "config.yaml", "script.sh", "build.rs", "index.html", "data.json",
                     "archive.tar.gz", "node.js", "com.apple.finder", "com.sw33tlie.macshot", "Safari.app", "user.id",
                     "self.view", "io.read()", "It works.In fact", "v1.2.3", "e.g.", "1.2.3.co2"] {
            assertNothing(in: text, [.domain, .host])
        }
    }

    // MARK: - Ordinary content

    func testOrdinaryScreensStayVisible() {
        for text in ["12:30 PM", "Page 3 of 12", "1920 × 1080", "com.apple.finder", "git commit -m \"Fix\"", "a1b2c3d",
                     "npm install react@18.2.0", "Bearer tokens are sent in a header", "max_tokens: 4096", "PWD=/Users/jane",
                     "Forgot your password?", "Token count", "#ff8800", "SHA-256", "24/7 support", "9:41", "Q4 2026",
                     "Secret Santa", "public.task_id", "Order #1234567", "€1.234.567,89", "10,000,000 rows", "100% (5/5)",
                     "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5", "enum Kind: String, CaseIterable", "00:01:02 → 00:03:04"] {
            assertNothing(in: text)
        }
    }

    // MARK: - Across lines

    /// Lines of a column from the top down, as Vision reports them: y up, each
    /// as wide as its text.
    private func column(_ texts: [String], x: CGFloat = 0, spacing: CGFloat = 26) -> [Line] {
        texts.enumerated().map { index, text in
            Line(text: text, bounds: CGRect(x: x, y: 1000 - CGFloat(index) * spacing,
                                            width: CGFloat(max(1, text.count)) * 10, height: 18))
        }
    }

    private func coveredLines(_ lines: [Line], _ kinds: Set<Kind> = SensitiveTextDetector.defaultKinds) -> [Int: String] {
        let matches = SensitiveTextDetector(kinds: kinds).matches(in: lines)
        return Dictionary(SensitiveTextDetector.covering(matches).map { ($0.lineIndex, String(lines[$0.lineIndex].text[$0.range])) },
                          uniquingKeysWith: { $0 + "…" + $1 })
    }

    private let begin = "-----BEGIN OPENSSH PRI" + "VATE KEY-----"
    private let end = "-----END OPENSSH PRI" + "VATE KEY-----"

    func testEveryLineBetweenTheEndsOfAKeyIsCovered() {
        // One line misread, one short, and a second column of ordinary text.
        let key = [begin, random(64), "b3Bl » bnNz°aC1r | ZXkt?", random(64, seed: 2), "Qw==", end]
        let lines = column(["$ cat id_ed25519"] + key + ["$ ls"]) + column(Array(repeating: "Notes", count: 8), x: 900)
        XCTAssertEqual(coveredLines(lines), Dictionary(uniqueKeysWithValues: key.indices.map { ($0 + 1, key[$0]) }))
        XCTAssertEqual(coveredLines(lines, [.email]), [:], "a type that is off must not cover anything")
    }

    func testAKeyWithOneEndOutOfSightIsCoveredAsFarAsItGoes() {
        let body = ["Proc-Type: 4,ENCRYPTED", random(64), random(64, seed: 2), random(40, seed: 3)]
        let cutBelow = column([begin] + body + ["jane@mac ~ % ls"])
        XCTAssertEqual(Set(coveredLines(cutBelow, [.privateKey]).keys), [0, 1, 2, 3, 4])
        let cutAbove = column(["Terminal — zsh — 80×24"] + body + [end, "Done"])
        XCTAssertEqual(Set(coveredLines(cutAbove, [.privateKey]).keys), [1, 2, 3, 4, 5])
    }

    func testTwoKeysDoNotCoverWhatIsBetweenThem() {
        let lines = column([begin, random(64), end, "The second key follows", begin, random(64, seed: 2), end])
        XCTAssertEqual(Set(coveredLines(lines, [.privateKey]).keys), [0, 1, 2, 4, 5, 6])
    }

    func testATokenIsCoveredToItsEndOverLineBreaks() {
        let first = "ghp_" + random(40), second = random(44, seed: 2), third = random(9, seed: 3)
        XCTAssertEqual(coveredLines(column([first, second, third, "$ ls"]), [.serviceToken]), [0: first, 1: second, 2: third])
        let bearer = "Authorization: Bearer " + random(50)
        XCTAssertEqual(coveredLines(column([bearer, second, "Accept: application/json"]), [.bearer]),
                       [0: "Bearer " + random(50), 1: second])
        let hex = random(40, from: "0123456789abcdef")
        XCTAssertEqual(coveredLines(column([hex, "deadbeef", "face it"]), [.hexKey]), [0: hex, 1: "deadbeef"])
    }

    func testWhatFollowsACompleteTokenStaysVisible() {
        let token = "ghp_" + random(36)
        for next in ["Copied to the clipboard", "db_host=prod2", "2026-12-22T10:00:01 started", "Expires in 90 days", "$ ls", ""] {
            XCTAssertEqual(coveredLines(column([token, next]), [.serviceToken]), [0: token], next)
        }
        // Closed on its own line, far above the next one, or beside it.
        XCTAssertEqual(Set(coveredLines(column(["\"\(token)\"", random(36)]), [.serviceToken]).keys), [0])
        XCTAssertEqual(Set(coveredLines(column([token, random(36)], spacing: 90), [.serviceToken]).keys), [0])
        XCTAssertEqual(Set(coveredLines(column([token]) + column([random(36)], x: 700), [.serviceToken]).keys), [0])
    }

    // MARK: - API

    func testOverlappingMatchesBecomeOneCover() {
        let text = "token=ghp_" + random(36) + " or jane@example.com"
        XCTAssertGreaterThan(everything.matches(in: text).count, 2)
        XCTAssertEqual(covered(text, Set(Kind.allCases)), ["token=ghp_" + random(36), "jane@example.com"])
    }

    func testEveryKindBelongsSomewhere() {
        XCTAssertEqual(Set(Kind.allCases.map(\.group)), Set(SensitiveTextDetector.Group.allCases))
        XCTAssertGreaterThan(Kind.privateKey.severity, Kind.email.severity)
        XCTAssertGreaterThan(Kind.email.severity, Kind.domain.severity)
        // Stored in the user's settings.
        XCTAssertEqual(Kind.allCases.map(\.rawValue), [
            "email", "phone", "ssn", "credit_card", "cvv", "expiry", "secret_assignment", "service_token", "aws_key", "jwt",
            "bearer", "private_key", "hex_key", "random_string", "ipv4", "ipv6", "mac_address", "url", "host", "domain",
        ])
    }

    /// Another thread per video frame: nothing here may need the main actor.
    func testDetectionRunsOnAnyThread() {
        let detector = everything
        let lines = column(["password: hunter2", "nothing here", "jane@example.com"])
        let expected = detector.matches(in: lines).count
        let counts = Counter()
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            counts.add(detector.matches(in: lines).count)
        }
        XCTAssertEqual(counts.total, expected * 64)
        XCTAssertGreaterThan(expected, 1)
    }

    private nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var sum = 0
        nonisolated func add(_ value: Int) { lock.withLock { sum += value } }
        nonisolated var total: Int { lock.withLock { sum } }
    }

    func testHostileInputDoesNotStallTheScan() {
        for unit in ["a", "a.", "1", "1.", "1 ", ":", "0:", "-", "=", "curl ", "ssh ", "scp ", "eyJ", "@", "://", "+1 ", "BEGIN ", "abcd1234 ", "Ab1|", "a. ",
                     "\"", "\\\"", "[", "$(", "-a", "a-", "--a_", "pass", "pass: ", "password ", "password for ", "password is ", "password (", "DBPASS=",
                     "--password ", "mysql -p", "security -p ", "docker login ", "machine a login ", "credentials: ", "<password ", "\"password\" a=\"b\" "] {
            let text = String(repeating: unit, count: 16_000 / unit.count)
            let start = Date()
            _ = everything.matches(in: text)
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, "scanning \"\(unit)\" over and over took too long")
        }
    }
}
