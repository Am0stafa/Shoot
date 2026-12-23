import XCTest

/// Secrets with nothing about them that says so: a password someone made up is
/// known only by what is written before it, beside it or above it. And the
/// ordinary text around the same words, which has to stay readable.
final class PlainSecretTests: XCTestCase {
    private typealias Line = SensitiveTextDetector.Line

    private let detector = SensitiveTextDetector(kinds: Set(SensitiveTextDetector.Kind.allCases.filter { $0.group == .secrets }))

    private func random(_ count: Int, seed: UInt64 = 7,
                        from alphabet: String = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789") -> String {
        var generator = SeededGenerator(seed: seed)
        return String((0..<count).map { _ in alphabet.randomElement(using: &generator)! })
    }

    private func hex(_ count: Int) -> String { random(count, from: "0123456789abcdef") }

    /// Whether all of `secret` is under covers.
    private func hides(_ secret: String, in lines: [Line]) -> Bool {
        guard let index = lines.firstIndex(where: { $0.text.contains(secret) }),
              let place = lines[index].text.range(of: secret, options: .backwards) else { return false }
        return SensitiveTextDetector.covering(detector.matches(in: lines)).contains {
            $0.lineIndex == index && $0.range.lowerBound <= place.lowerBound && $0.range.upperBound >= place.upperBound
        }
    }

    private func assertHidden(_ secret: String, in text: String, file: StaticString = #filePath, line: UInt = #line) {
        let whole = Line(text: text, bounds: CGRect(x: 0, y: 0, width: text.count * 8, height: 14))
        XCTAssertTrue(hides(secret, in: [whole]), "\"\(secret)\" can be read in \"\(text)\"", file: file, line: line)
    }

    /// Rows from the top down, their cells at fixed places. An empty string is
    /// an empty cell, and a row without cells an empty line.
    private func page(_ rows: [[String]], columns: [CGFloat] = [0, 220, 440, 660], spacing: CGFloat = 26) -> [Line] {
        rows.enumerated().flatMap { row, cells in
            zip(cells, columns).filter { !$0.0.isEmpty }.map { text, x in
                Line(text: text, bounds: CGRect(x: x, y: 5000 - CGFloat(row) * spacing, width: CGFloat(text.count) * 7.5, height: 14))
            }
        }
    }

    private func covered(_ lines: [Line]) -> [String] {
        SensitiveTextDetector.covering(detector.matches(in: lines)).map { String(lines[$0.lineIndex].text[$0.range]) }
    }

    // MARK: - In one line

    func testPasswordsGivenToCommandsAreCovered() {
        for (text, secret) in [
            ("docker login ghcr.io -u jane --password hunter2", "hunter2"),
            (#"CMD ["app", "--password", "swordfish"]"#, "swordfish"),
            ("helm pull app --username jane --password \"Winter 2024!\" --version 2", "Winter 2024!"),
            ("vault kv get --token s.Kq9 secret/app", "s.Kq9"),
            ("tool --api-key abc-123 run", "abc-123"), ("tool --client-secret 'a b' run", "a b"),
            ("twine upload -u jane --pass hunter2", "hunter2"), ("curl --oauth2-bearer abc.123 https://api.test", "abc.123"),
            ("keytool -list -keystore a.jks -storepass swordfish", "swordfish"),
            ("openssl pkcs12 -in a.p12 -passin pass:hunter2 -nodes", "hunter2"),
            ("mysql -h db1 -u root -phunter2 shop", "hunter2"), ("mysqldump -uroot -p'Winter 2024!' shop > a.sql", "Winter 2024!"),
            ("mariadb -phunter2", "hunter2"), ("sshpass -p hunter2 ssh root@db1", "hunter2"),
            ("docker login -u jane -p hunter2", "hunter2"), ("redis-cli -h cache -a hunter2 ping", "hunter2"),
            ("az login --service-principal -u app -p hunter2 --tenant t1", "hunter2"), ("7z a -phunter2 a.7z notes", "hunter2"),
            ("mongosh --port 27017 -u jane -p hunter2", "hunter2"), ("ldapsearch -x -D cn=jane -w hunter2 uid=joe", "hunter2"),
            ("zip -r -P hunter2 a.zip notes", "hunter2"), ("unzip -P hunter2 a.zip", "hunter2"),
            ("security unlock-keychain -p hunter2 build.keychain", "hunter2"),
            ("security import cert.p12 -k build.keychain -P hunter2 -T /usr/bin/codesign", "hunter2"),
            ("security add-generic-password -a jane -s vpn -w hunter2", "hunter2"),
        ] {
            assertHidden(secret, in: text)
        }
    }

    func testShortAndSpokenNamesAreNamesToo() {
        for (text, secret) in [
            ("pass: 'hunter2'", "hunter2"), (#"{"user":"jane","pass":"hunter2"}"#, "hunter2"), ("PASS=hunter2", "hunter2"),
            ("export DBPASS=hunter2", "hunter2"), ("user: jane pass: swordfish", "swordfish"), ("USER: jane  PASS: hunter2", "hunter2"),
            ("pw: hunter2", "hunter2"), ("root pw = swordfish", "swordfish"), ("DB_PW=hunter2", "hunter2"),
            ("password is: swordfish", "swordfish"), ("The password is hunter2, don't pass it on.", "hunter2"),
            ("Wi-Fi password is \"open sesame\"", "open sesame"), ("The passcode is 482913", "482913"),
            ("//registry.npmjs.org/:_auth=aHVudGVyMg==", "aHVudGVyMg=="),
            ("machine api.test login jane password swordfish", "swordfish"), ("login jane password hunter2", "hunter2"),
            ("default login jane password swordfish", "swordfish"), ("requirepass foobared", "foobared"),
            ("CREATE USER jane IDENTIFIED BY swordfish;", "swordfish"), ("ALTER ROLE jane WITH PASSWORD 'swordfish';", "swordfish"),
            ("Password – hunter2", "hunter2"), ("Password (root): swordfish", "swordfish"),
            ("The password for staging is hunter2", "hunter2"), ("password for the guest network: open sesame", "open sesame"),
            ("API_KEY k3y-9f22", "k3y-9f22"), ("Credentials: jane / swordfish", "swordfish"), ("login: admin/admin", "admin/admin"),
            ("<password>swordfish</password>", "swordfish"), ("<db:password xml:space=\"preserve\">open sesame</db:password>", "open sesame"),
            (#"{"name": "DB_PASSWORD", "value": "swordfish"}"#, "swordfish"),
            (#"<input name="password" type="text" value="swordfish">"#, "swordfish"),
            ("passwords = ['swordfish', 'open sesame']", "'swordfish', 'open sesame'"), ("PIN: 4829", "4829"), ("Your PIN is 482913", "482913"),
            ("password: ${DB_PASSWORD:-swordfish}", "swordfish"), ("password=$(echo -n swordfish | base64)", "swordfish"),
            ("APP_KEY=base64:kR3v+" + random(36) + "/x=", "base64:kR3v+" + random(36) + "/x="),
        ] {
            assertHidden(secret, in: text)
        }
    }

    func testAPasswordIsCoveredWithItsSpacesAndQuotes() {
        for (text, secret) in [
            ("password: Winter 2024!", "Winter 2024!"), ("DB_PASSWORD=Winter 2024!", "Winter 2024!"),
            ("Password: Winter 2024! # prod", "Winter 2024!"), ("password=Winter 2024! host=db1", "Winter 2024!"),
            ("passphrase: correct horse battery staple", "correct horse battery staple"),
            ("Passphrase: one two three four five six seven", "one two three four five six seven"),
            (#"{"password": "a\"b c", "user": "jane"}"#, #"a\"b c"#),
            (#""{\"password\":\"Winter 2024!\",\"user\":\"jane\"}""#, "Winter 2024!"),
            ("password: `Winter 2024!`", "Winter 2024!"),
        ] {
            assertHidden(secret, in: text)
        }
    }

    /// Vision takes a 0 for an O now and then, and a 1 for an l.
    func testHexKeysAreCoveredWithAMisreadLetterOrAPrefix() {
        let key = hex(40)
        for text in [key, "O" + key.dropFirst(), key.dropLast(20) + "l" + key.suffix(19), "I" + key.dropFirst(2) + "o",
                     "0x" + hex(64), "shp" + "at_" + hex(32), "da" + "pi" + hex(32), "sb" + "p_" + key, "SK" + hex(32)] {
            assertHidden(text.contains("_") ? String(text.split(separator: "_")[1]) : text, in: "key \(text) in use")
        }
        let age = "AGE-SECRET-KEY-" + "1" + random(58, from: "QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L")
        assertHidden(age, in: age)
        assertHidden(age, in: "identity: \(age)")
    }

    /// Letters of other alphabets in a token, a letter for another in a command, and a
    /// space in front of the last ones: all seen from Vision on real pages.
    func testMisreadLettersDoNotHideASecret() {
        let key = hex(40), token = random(40)
        func misread(_ text: String, _ letters: [Character: Character]) -> String { String(text.map { letters[$0] ?? $0 }) }
        for text in [misread(key, ["a": "а"]), misread(key, ["c": "с", "e": "е"]), misread(key, ["0": "Ø", "3": "З"]),
                     misread(key, ["0": "ø", "6": "б"]), misread("gh" + "p_" + token, ["p": "р", "K": "К"]),
                     misread("AK" + "IA" + "MHTBX7PQ2KROYAEC", ["K": "К", "M": "М", "H": "Н"]),
                     misread("y+hh" + token + "+B/niO=", ["X": "Х", "N": "Ν"])] {
            assertHidden(text, in: text)
            assertHidden(text, in: "Ключ № 1: " + text)
        }
        for (text, secret) in [
            ("арі_key = abc-1234", "abc-1234"), ("Раѕѕword: swordfish", "swordfish"), ("DB_РАSSWORD=hunter2", "hunter2"),
            ("mysal -h db1 -u root -phunter2 shop", "hunter2"),
        ] {
            assertHidden(secret, in: text)
        }
        let token2 = "gh" + "p_" + random(32, seed: 9) + "7J"
        assertHidden(token2 + " lpBW", in: "export GITHUB_TOKEN=\(token2) lpBW")
        // Without a digit in it, as one of a thousand keys is.
        let letters = random(40, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        assertHidden(letters, in: "key \(letters)")
    }

    // MARK: - Beside and below a label

    func testTheValueBesideALabelIsCovered() {
        let basic = "Basic " + Data("jane:hunter2".utf8).base64EncodedString()
        for (label, secret) in [
            ("Password:", "swordfish"), ("Password", "hunter2"), ("Database password", "Winter2024!"), ("Password:", "Winter 2024!"),
            ("API key:", "abc-123"), ("Client secret", "k3y-9f22"), ("db.password =", "swordfish"), ("\"token\":", "\"abc 123\""),
            ("Passphrase", "correct horse battery staple"), ("Authorization:", basic), ("authorization", basic),
            ("Cookie", "session=abc; theme=dark"), ("Personal access token", "ab12-cd34"), ("Passcode", "4829"),
            ("Password", "Swordfish"), ("password", "swordfish"),
        ] {
            let lines = page([["User", "jane"], [label, secret], ["Server", "db1"]])
            XCTAssertEqual(covered(lines), [secret], "beside \"\(label)\"")
        }
    }

    func testTheValueBelowALabelIsCovered() {
        for (label, secret) in [("Password:", "swordfish"), ("Password", "hunter2"), ("API Key", "abc-1234"), ("password: |", "hunter2"),
                                ("\"password\":", "\"Winter 2024!\""), ("Passphrase:", "correct horse battery staple"),
                                ("New password", "Winter2024!"), ("Password:", "mypassword"), ("Secret access key", "wJalr/bPxRfi")] {
            for spacing in [CGFloat(18), 34, 44] {
                let lines = page([["Email"], ["jane"], [label], [secret], ["Remember me"]], spacing: spacing)
                XCTAssertEqual(covered(lines), [secret], "below \"\(label)\", \(spacing) points apart")
            }
        }
        let netrc = page([["machine api.test"], ["", "login jane"], ["", "password swordfish"]], columns: [0, 16])
        XCTAssertEqual(covered(netrc), ["swordfish"])
        let sheet = page([["USER: admin"], ["PASS: swordfish"]])
        XCTAssertTrue(hides("swordfish", in: sheet))
        for rows in [[["- name: DB_PASSWORD"], ["  value: swordfish"]], [["<key>password</key>"], ["<string>swordfish</string>"]],
                     [["password", "= swordfish"]], [["DB_PASSWORD", "swordfish", "Updated 3 days ago"]],
                     [["- --password"], ["- swordfish"], ["- --verbose"]]] {
            XCTAssertEqual(covered(page(rows)), ["swordfish"], "\(rows)")
        }
        XCTAssertEqual(covered(page([["what's the wifi password?"], ["open-sesame-42"]])), ["open-sesame-42"])
    }

    func testAColumnOfPasswordsIsCoveredToItsEnd() {
        let lines = page([["User", "Password", "Role"], ["jane", "hunter2", "Admin"], ["joe", "swordfish", "Editor"],
                          ["anna", "Winter2024!", "Viewer"], ["Total: 3", "", ""]])
        XCTAssertEqual(covered(lines), ["hunter2", "swordfish", "Winter2024!"])

        // As databases print them. Vision reads a row in one piece or in several.
        let rows = [["id", "email", "password"], ["1", "jane", "swordfish"], ["2", "joe", "open sesame"], ["3", "anna", "NULL"]]
        for (frame, separator) in [("+----+-------+-------------+", "|"), ("────┼───────┼─────────────", "│")] {
            let whole = rows.map { [separator + " " + $0.joined(separator: " \(separator) ") + " " + separator] }
            let table = [[frame], whole[0], [frame]] + whole[1...] + [[frame], ["(3 rows)"]]
            XCTAssertEqual(covered(page(table, spacing: 17)), ["swordfish", "open sesame"], separator)
            let cells = page(rows.map { $0.map { separator + " " + $0 } }, columns: [0, 60, 160], spacing: 17)
            XCTAssertEqual(covered(cells), ["swordfish", "open sesame"], separator)
        }
    }

    /// The places of every line, in points: from, to, bottom, height.
    private func reading(_ text: String) -> [Line] {
        text.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 4)
            let numbers = parts.prefix(4).map { CGFloat(Double($0) ?? 0) }
            return Line(text: String(parts[4]), bounds: CGRect(x: numbers[0], y: numbers[2], width: numbers[1] - numbers[0], height: numbers[3]))
        }
    }

    /// What Vision made of three tables: it drops the rules, most of the lines between
    /// the cells and all spaces, and cuts the rows where it likes.
    func testTablesAreReadAsVisionSeesThem() {
        // mysql
        XCTAssertEqual(covered(reading("""
            20 215 126 11 mysql> select * from accounts;
            32 47 100 10 id
            65 93 99 10 user
            118 172 98 10 password
            218 263 99 11 active
            39 47 73 10 1
            50 93 72 11 | jane
            119 179 73 10 swordfish
            251 259 73 10 1
            39 47 60 10 2
            54 87 58 12 | joe
            118 192 60 11 Winter2024!
            32 48 47 10 10
            50 93 46 11 | anna
            118 146 47 10 NULL
            19 178 20 11 3 rows in set (0.00 sec)
            """)), ["swordfish", "Winter2024!"])
        // psql, without a line left
        XCTAssertEqual(covered(reading("""
            20 260 112 12 shop=# select * from accounts;
            28 58 96 13 id
            105 145 95 14 email
            231 294 95 12 password
            334 373 97 12 role
            35 43 67 10 1
            49 192 63 15 jane@example.com
            215 290 66 15 swordfish
            340 380 66 12 admin
            35 185 49 14 2 joe@example.com
            215 302 49 13 open sesame
            340 388 51 12 viewer
            35 192 34 14 3 anna@example.com
            340 388 35 13 viewer
            20 81 21 12 (3 rows)
            """)), ["swordfish", "open sesame"])
        // The head in one piece, the rows in two
        XCTAssertEqual(covered(reading("""
            26 180 106 20 id | email | password
            34 94 74 15 1 | jane
            120 188 76 13 swordfish
            33 86 56 18 2 | joe
            118 201 58 13 open sesame
            """)), ["swordfish", "open sesame"])
        // Vault
        XCTAssertEqual(covered(page([["Key", "Value"], ["---", "-----"], ["password", "swordfish"], ["username", "jane"]], spacing: 17)),
                       ["swordfish"])
    }

    func testPagesFullOfNamesDoNotStallTheScan() {
        for text in ["password", "password:", "| password |", "| password | a | password |", "- --password", "PASS: a"] {
            let start = Date()
            _ = detector.matches(in: page(Array(repeating: [text, text], count: 500)))
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, "a page of \"\(text)\" took too long")
        }
    }

    // MARK: - Ordinary text

    /// Lines around the same words, as they are on many a screen.
    private let ordinaryLines = """
        Forgot your password?
        Change Password…
        Reset password
        Show password
        Enter your password
        Passwords & Accounts
        Password must be at least 12 characters
        Your password was changed 3 days ago
        Password is required
        Password is incorrect. Try again.
        The password is not valid
        The password is case sensitive
        The password is stored as a salted hash
        Password strength: weak
        Save password for github.com?
        Passwords do not match
        Password updated on 22 December
        Saved passwords (12)
        This password has appeared in a data leak
        Never share your password, not even with support
        If the password is wrong, the account is locked after 5 attempts
        Sign in with a passkey instead of a password
        One-time passcode sent to your phone
        Require Passcode Immediately
        Turn Passcode Off
        Token expired
        The token is valid for one hour
        The token is invalid or has expired
        Create new token
        Access tokens
        Token usage by model
        Token count
        max_tokens: 4096
        prompt_tokens: 812
        API keys (3)
        API key created
        The API key is read from the environment
        Your API key is missing
        Private key missing
        Secret scanning is on
        Rotate the secret every 90 days
        The secret is out
        Secret Santa
        The key to success: start early
        Key: C major
        Keyboard: U.S.
        public key: shown to everyone
        primary_key: id
        sort_key = name
        Session timeout: 30 minutes
        Authorization required
        Authorization: OAuth 2.0
        Auth: enabled
        Cookies are off
        Accept all cookies
        Boarding pass: Gate B12
        Season Pass
        First pass: read everything
        Render pass: shadows
        Pass: 12, fail: 0
        pass 34
        PASS: testLogin (0.03 seconds)
        --- PASS: TestParse (0.00s)
        PASS  src/app.test.js
        # PASS: 12
        3 tests pass: nothing else to do
        Tests: 2 failed, 40 passed
        We pass the token in a header
        Pass the password on standard input
        compass: 270°
        bypass: false
        allowBypass = true
        PW stands for petawatt
        Do not use --password on the command line
        The --token flag is required
        Use --password-stdin instead
        -p, --password string   Password
        --password <password>   Password for the registry
        --token TOKEN           Access token to use
        --token-file path       File with the token
        usage: login [--user NAME] [--password PASSWORD]
        gh auth token --hostname github.com
        mysql -u root -p shop
        mysql --protocol=tcp --port 3306
        mkdir -p build/output
        docker run -p 8080:80 nginx
        ssh -p 2222 db1
        cp -pR macshot build/
        password: String
        var token: String?
        password: string;
        token: str | None = None
        secret: Optional[str]
        "password": {
        "token": null,
        password: true
        if password == nil {
        guard let token else { return }
        def login(user, password):
        SELECT password FROM users
        password VARCHAR(255) NOT NULL
        @param password The password to check
        import { token } from './auth'
        pass  # not implemented yet
        PasswordAuthentication no
        password_file: /run/secrets/db
        passwordPolicy: strict
        PWD=/Users/jane
        OLDPWD=/tmp
        SSH_AUTH_SOCK=/private/tmp/agent.sock
        Password authentication failed for user "jane"
        sudo: 3 incorrect password attempts
        [sudo] password for jane:
        Enter passphrase for key '/Users/jane/.ssh/id_ed25519':
        jane@db1's password:
        login: jane
        Last login: Tue Dec 22 10:00:01 on ttys001
        commit 3f2a9c1
        #ff8800
        0xDEADBEEF
        libcrypto.so.3 (0x00007f8e5c000000)
        SHA-256
        550e8400-e29b-41d4-a716-446655440000
        a1b2c3d4 e5f6a7b8 c9d0e1f2 a3b4c5d6
        3c22fb901a5d   nginx:latest   "/docker-entrypoint"
        Basic information
        Basic Authentication
        Bearer tokens are sent in a header
        Password: ••••••••
        password: ***
        The options --password and --token are read from the environment
        Password for this account: Change…
        A password of 12 characters is enough
        password-protected
        passwordless sign-in
        The password field lost its focus
        Password for 'https://github.com':
        Username for 'https://github.com':
        Passwords: 1,204
        Passwords: 3 compromised
        pin: 13
        Pinned: 4 items
        Credentials: required
        Logins: 12 / 34
        Last login: 10:32
        kubectl get secret db-credentials -o yaml
        docker build --secret id=npm,src=.npmrc .
        curl -H "Authorization: token $GITHUB_TOKEN" https://api.github.com
        docker login -u jane -p "$DOCKER_PASSWORD"
        password: ${{ secrets.DOCKER_PASSWORD }}
        token: ${GITHUB_TOKEN}
        PGPASSWORD=$(vault read -field=password db) psql
        password: <your password>
        usage: login <user> <password>
        <label for="password">Password</label>
        <input type="password" name="password" placeholder="Password">
        <key>password</key>
        password: { type: String, required: true }
        Set requirepass to protect Redis
        security find-generic-password -w -s vpn
        ssh-keygen -p -f key
        kind: Secret
        type: kubernetes.io/service-account-token
        token.length
        Token: Bearer
        3f 2a 9c 1b 55 8e 00 7f 3f 2a 9c 1b 55 8e 00 7f
        00000010  a1b2c3d4 e5f6a7b8 c9d0e1f2 a3b4c5d6  |................|
        Сбросить пароль
        Токен доступа истёк 22.12.2026
        Ο κωδικός πρόσβασης δεν είναι σωστός
        Høyesterettsdommerkandidater
        """.components(separatedBy: "\n")

    /// The same words as headings, in menus, tables, documents and terminals.
    private func ordinaryPages() -> [String: [Line]] {
        [
            "settings": page([["General"], ["Password"], ["Notifications"], ["API key"], ["Billing"], ["Access token"], ["Sessions"]],
                             spacing: 32),
            "sign-in form": page([["Email"], ["jane"], ["Password"], ["Forgot password?"], ["Sign in"]], spacing: 34),
            "account": page([["Email", "jane", "Change"], ["Password", "Change…"], ["Passcode", "Not set"], ["API key", "None"],
                             ["Token", "Expired"], ["Client secret", "Required"]]),
            "API reference": page([["Parameter", "Type", "Required", "Description"], ["user", "string", "yes", "The user's name"],
                                   ["password", "string", "yes", "The user's password"], ["token", "string", "no", "A token from /login"],
                                   ["secret", "boolean", "optional", "Hides the value"]]),
            "tokens": page([["Personal access tokens"], ["ci-deploy", "repo, workflow", "Expires in 30 days"],
                            ["laptop", "read:org", "Never used"], ["Generate new token"]]),
            "terminal": page([["$ sudo ls"], ["Password:"], ["Applications  Library  Users"], ["$ sudo whoami"], ["$ ssh db1"],
                              ["jane@db1's password:"], ["Last login: Tue Dec 22 10:00:01 on ttys001"]], spacing: 17),
            "schema": page([["password:"], ["", "type: string"], ["", "description: The user's password"], ["token:"],
                            ["", "type: string"], ["", "required: true"]], columns: [0, 16], spacing: 18),
            "document": page([["To sign in for the first time, enter the name of your account and your password"],
                              ["and press Return. If you have lost it, ask an administrator for a new password."],
                              ["He or she can also create an access token"], ["that ends after a day."]], spacing: 18),
            "code": page([["let password"], ["let user"], ["init(user: User, password"], ["return token"], ["}"], ["\"password\","],
                          ["\"remember_me\","], ["\"token\","], ["\"id\""]], spacing: 18),
            "manifest": page([["- name: DB_PASSWORD"], ["", "valueFrom:"], ["", "secretKeyRef:"], ["", "name: db"],
                              ["<key>AllowPassword</key>"], ["<true/>"]], columns: [0, 16], spacing: 18),
            "variables": page([["STRIPE_SECRET_KEY", "Production", "Added 3d ago"], ["DB_PASSWORD", "Preview", "Updated yesterday"],
                               ["API_TOKEN", "Encrypted", "Dec 22"], ["DB_PASS", "••••••••", "Yesterday"]]),
            "shell": page([["$ sudo -v"], ["Password:"], ["jane@mac ~ % whoami"], ["jane"], ["$ su"], ["Password:"],
                           ["bash-5.2# id"], ["$ sudo pwd"], ["Password:"], ["/Users/jane/work"]], spacing: 17),
            "tabs": page([["Profile", "Password", "Notifications", "Billing"], ["Full name", "Jane"], ["About me", "Writer"]]),
            "security": page([["Password", "Last changed 3 days ago", "Change"], ["Two-factor", "Off", "Enable"], ["Passkeys", "2", "Manage"]]),
            "lock screen": page([["Require password", "Immediately"], ["Password hint", "None"], ["Password", "Default"], ["Passcode", "On"]]),
            "menu": page([["Copy password", "⇧⌘C"], ["Password", "⌥⌘P"], ["Forgot password?", "Login"]]),
            "columns": page([["column", "type", "null"], ["id", "integer", "no"], ["password", "text", "no"], ["email", "text", "yes"],
                             ["token", "varchar(64)", "yes"]]),
            "Markdown": page([["| Name | Type | Required |"], ["| --- | --- | --- |"], ["| password | string | yes |"], ["| email | string | no |"],
                              ["| token | string | no |"]], spacing: 18),
            "release notes": page([["Fixed: the password"], ["field lost its focus"], ["New: copy a token"], ["with one click"]]),
        ]
    }

    /// Rules that find more secrets must not pay for it with ordinary text.
    func testOrdinaryTextStaysReadable() {
        let lines = ordinaryLines.compactMap { text -> String? in
            let found = covered([Line(text: text, bounds: CGRect(x: 0, y: 0, width: text.count * 8, height: 14))])
            return found.isEmpty ? nil : "\(text) -> \(found)"
        }
        let pages = ordinaryPages().mapValues(covered).filter { !$0.value.isEmpty }
        XCTAssertEqual(lines, [])
        XCTAssertEqual(pages, [:])
    }
}
