import XCTest

/// What failure texts look like in the system's languages, with names in them
/// that must not come out.
final class PrivateTextScrubberTests: XCTestCase {
    private let scrubber = PrivateTextScrubber(names: ["annas", "Anna Schmidt", "Anna", "Schmidt", "Annas MacBook Pro"])

    private func check(_ text: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(scrubber.scrub(text), expected, file: file, line: line)
    }

    func testQuotedNamesGoAndTheReasonStays() {
        check("The file “Offer for Acme.png” couldn’t be saved because the volume “Backup” is out of space.",
              "The file “…” couldn’t be saved because the volume “…” is out of space.")
        check("Die Datei „Angebot Müller.png“ konnte nicht gesichert werden.", "Die Datei „…“ konnte nicht gesichert werden.")
        check("Le fichier « Devis Dupont » n’a pas pu être enregistré.", "Le fichier «…» n’a pas pu être enregistré.")
        check("Filen ”Löner 2026.xlsx” kunde inte flyttas till ”Privat”.", "Filen ”…” kunde inte flyttas till ”…”.")
        check("Filen »Løn.xlsx« kunne ikke gemmes.", "Filen »…« kunne ikke gemmes.")
        check("Tiedostoa »Palkat» ei voitu tallentaa.", "Tiedostoa »…» ei voitu tallentaa.")
        check("ファイル「見積書.png」を保存できませんでした。", "ファイル「…」を保存できませんでした。")
        check("未能存储文件“报价单”。", "未能存储文件“…”。")
        check("‘견적서’을(를) 저장할 수 없습니다.", "‘…’을(를) 저장할 수 없습니다.")
        check("“Teklif” dosyası kaydedilemedi, “Teklif”in yeri dolu.", "“…” dosyası kaydedilemedi, “…”in yeri dolu.")
        check("Could not write \"Plan B\" to 'My Disk'.", "Could not write \"…\" to '…'.")
    }

    func testNamesThatHoldQuotationMarksGoWhole() {
        check("The file “The “best” offer” couldn’t be saved.", "The file “…” couldn’t be saved.")
        check("Filen ”Det ”bästa” anbudet” kunde inte sparas.", "Filen ”…” kunde inte sparas.")
        check("Could not open \"27\"-display.psd\" now.", "Could not open \"…\" now.")
        check("The file ‘Anna’s offer’ is locked.", "The file ‘…’ is locked.")
    }

    func testAQuotationThatNeverEndsTakesTheRest() {
        check("Cannot open “Offer for Acme and then some", "Cannot open “…")
    }

    func testApostrophesAreNotQuotations() {
        check("The disk couldn’t be read, and the users’ settings weren't changed.",
              "The disk couldn’t be read, and the users’ settings weren't changed.")
        check("Impossible d'ouvrir l’image de l'écran.", "Impossible d'ouvrir l’image de l'écran.")
    }

    /// Chinese and Japanese put no space before a quotation, so a name that begins with a bracket
    /// or a symbol makes the first mark look like the last one.
    func testNamesThatBeginWithABracketOrASymbolGo() {
        check("未能存储文件“（报价）阿克米”，因为磁盘已满。", "未能存储文件“…”，因为磁盘已满。")
        check("无法将“甲”移到“(乙)”。", "无法将“…”移到“…”。")
        check("ファイル「【重要】見積書」を保存できませんでした。", "ファイル「…」を保存できませんでした。")
        check("无法打开“（报价）阿克米", "无法打开“…")
        check("Kan '(2) Offerte Acme' niet openen.", "Kan '…' niet openen.")
        check("Kan ‘_offerte’ niet verplaatsen naar '#1 Acme'.", "Kan ‘…’ niet verplaatsen naar '…'.")
        check("לא ניתן לשמור ב״(גיבוי) של אנה״.", "לא ניתן לשמור ב״…״.")
        // Behind signs for the writing direction, which nobody sees.
        check("\u{200F}״(הצעה) לאקמה״ כבר קיים.", "\u{200F}״…״ כבר קיים.")
    }

    /// The name goes on after a mark that seems to end it, or another name begins: both have to go.
    func testWhatStandsBetweenTwoPossibleQuotationsGoes() {
        check("Could not open \"27\"-display.psd\", the disk is full.", "Could not open \"…\", the disk is full.")
        check("Der Name „27“-Plan Acme“, der schon benutzt wird.", "Der Name „…“, der schon benutzt wird.")
        check("无法将\"甲\"移到\"(乙)丙\"文件夹", "无法将\"…\"文件夹")
        check("The file ‘Users’ offers’ is locked.", "The file ‘…’ is locked.")
        check("‘Users’ offers’에 접근할 수 없습니다.", "‘…’에 접근할 수 없습니다.")
        check("The 27\", 5K display is asleep.", "The 27\", 5K display is asleep.")
    }

    /// As macOS writes them. Hebrew has the marks it quotes with inside of words too.
    func testHebrewQuotationsGoAndAbbreviationsStay() {
        check("לא ניתן לשמור את הקובץ ״הצעה לאקמה״ משום שאמצעי האחסון ״גיבוי״ מוגדר לקריאה בלבד.",
              "לא ניתן לשמור את הקובץ ״…״ משום שאמצעי האחסון ״…״ מוגדר לקריאה בלבד.")
        check("אין לך הרשאה לשמור את הקובץ ״דו״ח שנתי״ בתיקיה ״צ׳אט״.", "אין לך הרשאה לשמור את הקובץ ״…״ בתיקיה ״…״.")
        check("הפרופיל ׳אנה׳ אינו מכיל צבעים.", "הפרופיל ׳…׳ אינו מכיל צבעים.")
        check("הפרופיל ׳צ׳אט עם דנה׳ אינו מכיל צבעים.", "הפרופיל ׳…׳ אינו מכיל צבעים.")
        check("הקובץ ״הצעה לאקמה” נעול.", "הקובץ ״…” נעול.")
        check("לא ניתן לפתוח את ״הצעה לאקמה", "לא ניתן לפתוח את ״…")
        let words = "שגיאת דוא״ל: דו״ח של 15 מ״מ בארה״ב, צ׳אט מס׳ 5"
        check(words, words)
    }

    /// "In" and "and" are a letter that is written together with the quotation.
    func testHebrewQuotationsBeginInsideOfAWord() {
        check("לא ניתן היה לשמור ב״גיבוי של אנה״.", "לא ניתן היה לשמור ב״…״.")
        check("אין מקום ב״א״ וב״גיבוי״", "אין מקום ב״…״ וב״…״")
        check("לא ניתן לפתוח ב״הצעה לאקמה", "לא ניתן לפתוח ב״…")
        check("לא ניתן לשמור ב׳גיבוי׳.", "לא ניתן לשמור ב׳…׳.")
        // Latin names too.
        check("לא ניתן להעביר מ״Acme״ ל׳Acme 2׳.", "לא ניתן להעביר מ״…״ ל׳…׳.")
    }

    func testPathsFilesAndFoldersGo() {
        check("Not found: /Users/annas/Desktop/Offer.png", "Not found: <path>")
        check("Not found: /Users/annas/My Secret Folder/Offer for Acme.png (code 2)", "Not found: <path> (code 2)")
        check("Cannot read ~/Pictures/Family", "Cannot read <path>")
        check("Cannot create /Volumes/Private Disk/Offers because it is read-only", "Cannot create <path>")
        check("Save failed: Offer for Acme 3.png", "Save failed: <file>")
        check("Upload stopped, Offer.mp4 is gone", "Upload stopped, <file> is gone")
        check("No key Clients/Acme/2026", "No key <path>")
    }

    func testOrdinaryWordsWithSlashesStay() {
        check("I/O error, 1/2 done, MP4/GIF, N/A", "I/O error, 1/2 done, MP4/GIF, N/A")
        check("NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)", "NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)")
        check("macshot.MP4WriterSession.WriterError finalizationTimedOut", "macshot.MP4WriterSession.WriterError finalizationTimedOut")
    }

    func testLinksAddressesAndKeysGo() {
        check("Uploaded to https://ibb.co/AbCdEf?x=1 now", "Uploaded to <link> now")
        check("See www.example.com/anna", "See <link>")
        check("s3://my-bucket/private.png is missing", "<link> is missing")
        check("The user anna.schmidt@example.com has no access", "The user <e-mail> has no access")
        check("No route to 192.168.178.23", "No route to <address>")
        check("User: arn:aws:iam::123456789012:user/anna may not write", "User: <id> may not write")
        check("Key c2c63d156c6baa11136a464dcd22a404 is invalid", "Key <id> is invalid")
        check("Key AKIAIOSFODNNEXAMPLE is unknown", "Key <id> is unknown")
        check("Bad token ya29.a0AfH6SMBx-1234567890abcdefghij", "Bad token <id>")
        check("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhbm5hIn0.SflKx is not valid", "<id> is not valid")
        check("Secret wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "Secret <path>")
        check("File not found: 1a2B3c4D5e6F7g8H9i0JkLmNoPqRsTuVw", "File not found: <id>")
    }

    func testKnownNamesGoWhereverTheyStand() {
        check("annas-macbook.local did not answer Anna Schmidt", "<name>-macbook.local did not answer <name>")
        check("Annas MacBook Pro is asleep", "<name> is asleep")
        check("Input ANNA was unplugged", "Input <name> was unplugged")
        check("Savannah is a word", "Savannah is a word")
    }

    func testSeveralLinesBecomeOne() {
        check("First line\n/Users/annas/x\nlast line", "First line <path> last line")
    }

    /// A server's answer without spaces kept the main thread busy for as long as it was, squared.
    func testALongTextIsCutOffAtAPause() {
        let scrubber = PrivateTextScrubber(names: ["Anna"]), start = Date()
        for unit in ["abcdefghij", "abc.def.gh", "你好世界这是一个很长"] {
            XCTAssertEqual(scrubber.scrub(String(repeating: unit, count: 20_000)), "…", unit)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        // The limit is in the middle of the file's name, which has spaces and no ending any more.
        let text = "It said: " + String(repeating: "no, ", count: 246) + "my secret plan for Christmas.png and more"
        XCTAssertEqual(text.prefix(1_000).suffix(7), "my secr")
        XCTAssertEqual(scrubber.scrub(text), "It said: " + String(repeating: "no, ", count: 245) + "no, …")
        let short = "It said: " + String(repeating: "no, ", count: 240) + "never"
        XCTAssertEqual(scrubber.scrub(short), short)
    }

    func testAnEmptyNameChangesNothing() {
        XCTAssertEqual(PrivateTextScrubber(names: ["", " ", "a"]).scrub("a plain text"), "a plain text")
    }
}
