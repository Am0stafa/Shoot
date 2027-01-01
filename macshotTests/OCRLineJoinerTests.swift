import Cocoa
import XCTest

/// "Join lines" puts a paragraph back on one line. The breaks that a layout
/// made go, and all others stay: a list that became one line is worse than a
/// paragraph that kept its lines.
final class OCRLineJoinerTests: XCTestCase {

    // MARK: - Pages

    /// How the paragraphs of a page are set.
    private struct Layout {
        var width: CGFloat = 5000
        var font = NSFont.systemFont(ofSize: 13)
        var alignment = NSTextAlignment.natural
        var spacing: CGFloat = 0
        var firstLineIndent: CGFloat = 0
        /// Of the lines after the first one, and of the text behind a tab.
        var indent: CGFloat = 0
        /// In font sizes.
        var lineHeight: CGFloat = 1.45
        var dividesWords = false
        /// Korean can break after any syllable, or only between words.
        var keepsKoreanWords = false
        var isRightToLeft = false
    }

    /// The lines the recognizer finds on such a page. Like Vision's, its boxes
    /// hug the letters and are a bit off. `errors` picks how.
    private func recognize(_ paragraphs: [String], _ layout: Layout, errors: Int = 0) -> [OCRTextLine] {
        let style = NSMutableParagraphStyle()
        style.alignment = layout.alignment
        style.paragraphSpacing = layout.spacing
        style.firstLineHeadIndent = layout.firstLineIndent
        style.headIndent = layout.indent
        style.minimumLineHeight = layout.lineHeight * layout.font.pointSize
        style.maximumLineHeight = style.minimumLineHeight
        style.hyphenationFactor = layout.dividesWords ? 1 : 0
        style.lineBreakStrategy = layout.keepsKoreanWords ? .hangulWordPriority : []
        if layout.isRightToLeft { style.baseWritingDirection = .rightToLeft }
        if layout.indent > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: layout.indent)] }
        let text = NSTextStorage(string: paragraphs.joined(separator: "\n"), attributes: [.font: layout.font, .paragraphStyle: style])
        let page = NSTextContainer(size: NSSize(width: layout.width, height: 1_000_000)), manager = NSLayoutManager()
        page.lineFragmentPadding = 0
        manager.addTextContainer(page)
        text.addLayoutManager(manager)

        var lines: [OCRTextLine] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: page)) { place, _, _, glyphs, _ in
            let range = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let whole = text.mutableString.substring(with: range)
            let isFirst = range.location == 0 || text.mutableString.character(at: range.location - 1) == 10
            let isLast = whole.hasSuffix("\n") || NSMaxRange(range) == text.length
            var line = whole.trimmingCharacters(in: .whitespacesAndNewlines)
            if layout.dividesWords, !isLast, whole.last?.isLetter == true { line += "-" }

            let start = isFirst ? layout.firstLineIndent : layout.indent, parts = line.components(separatedBy: "\t")
            var width = (parts.last! as NSString).size(withAttributes: [.font: layout.font]).width + (parts.count > 1 ? layout.indent : 0)
            if layout.alignment == .justified, !isLast { width = layout.width - start }
            let x = layout.alignment == .center ? (layout.width - width) / 2 : layout.isRightToLeft ? layout.width - start - width : start

            // From line to line Vision's boxes are 2.5 pixels off on average.
            let off = [0.15, -0.1, 0, -0.15, 0.1, 0.05, -0.05][(lines.count + 3 * errors) % 7] * layout.font.pointSize
            let height = [0.95, 1.3, 1.15, 1.35, 1][(lines.count + errors) % 5] * layout.font.pointSize
            let y = 0.65 * off - place.minY - (style.minimumLineHeight + height) / 2
            lines.append(OCRTextLine(text: parts.joined(separator: " "),
                                     frame: CGRect(x: 2 * (x + off), y: 2 * y, width: 2 * (width - off), height: 2 * height)))
        }
        return lines
    }

    /// Lines as wide as their text, each at its indent. An empty one is a gap.
    private func lines(_ rows: (indent: CGFloat, text: String)...) -> [OCRTextLine] {
        rows.enumerated().compactMap { index, row in
            guard !row.text.isEmpty else { return nil }
            let width = (row.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 26)]).width
            return OCRTextLine(text: row.text, frame: CGRect(x: row.indent, y: CGFloat(-38 * index), width: width, height: 30))
        }
    }

    /// Lines the recognizer found in a real picture: x, y, width, height, text.
    private func recognized(_ rows: String) -> [OCRTextLine] {
        rows.components(separatedBy: "\n").map { row in
            let parts = row.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            let numbers = parts.prefix(4).map { CGFloat(Double($0)!) }
            return OCRTextLine(text: String(parts[4]), frame: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
        }
    }

    private func join(_ lines: [OCRTextLine], words: String = "") -> [String] {
        let words = Set(words.lowercased().split { !$0.isLetter }.map(String.init))
        return OCRLineJoiner.paragraphs(lines, isWord: { words.contains($0.lowercased()) }).map(\.text)
    }

    private func check(_ paragraphs: [String], _ layout: Layout, _ name: String, line: UInt = #line) {
        let text = paragraphs.map { $0.replacingOccurrences(of: "\t", with: " ") }
        for errors in 0..<3 {
            let lines = recognize(paragraphs, layout, errors: errors)
            XCTAssertGreaterThan(lines.count, paragraphs.count, "\(name): nothing was wrapped", line: line)
            XCTAssertEqual(join(lines, words: text.joined(separator: " ")), text,
                           "\(name), \(layout.width) points wide, from:\n" + lines.map { "\($0.frame!.integral) \($0.text)" }.joined(separator: "\n"),
                           line: line)
        }
    }

    /// The text at each width that puts `word` at the start of a line.
    private func check(_ text: String, startingALineWith word: String, line: UInt = #line) {
        var count = 0
        for width in stride(from: CGFloat(260), through: 420, by: 5) {
            guard recognize([text], Layout(width: width)).contains(where: { $0.text.hasPrefix(word + " ") }) else { continue }
            count += 1
            check([text], Layout(width: width), word, line: line)
        }
        XCTAssertGreaterThan(count, 0, "no line starts with \(word)", line: line)
    }

    // MARK: - Texts

    private static let english = [
        "The capture window opens on the display under the pointer and waits for a selection. Drag across the part of the screen you want to keep, or click a window to take all of it. Nothing is saved until you press a key or choose a button in the toolbar.",
        "Once the area is set, its edges can still be moved. Hold Shift to keep the proportions, or press the arrow keys to nudge the whole selection by one point at a time. The size is shown next to the corner you are dragging.",
    ]
    private static let german = [
        "Das Aufnahmefenster öffnet sich auf dem Bildschirm unter dem Mauszeiger und wartet auf eine Auswahl. Ziehe über den Teil des Bildschirms, den du behalten möchtest, oder klicke auf ein Fenster, um es ganz aufzunehmen.",
        "Sobald der Bereich festliegt, lassen sich seine Kanten noch verschieben. Halte die Umschalttaste gedrückt, um das Seitenverhältnis beizubehalten. Die Größe steht neben der Ecke, an der du ziehst.",
    ]
    private static let french = [
        "La fenêtre de capture s'ouvre sur l'écran où se trouve le pointeur et attend une sélection. Faites glisser sur la partie de l'écran à garder, ou cliquez sur une fenêtre pour la prendre en entier.",
        "Rien n'est enregistré avant que vous n'appuyiez sur une touche. La taille s'affiche à côté du coin que vous déplacez, et les flèches du clavier déplacent toute la sélection d'un point.",
    ]
    private static let russian = [
        "Окно съёмки открывается на том дисплее, где находится указатель, и ждёт выбора области. Проведите по той части экрана, которую хотите сохранить, или щёлкните по окну, чтобы снять его целиком.",
        "Когда область выбрана, её края ещё можно подвинуть. Удерживайте клавишу Shift, чтобы сохранить пропорции. Размер виден рядом с углом, который вы тянете.",
    ]
    private static let chinese = [
        "截图窗口会在指针所在的显示器上打开，并等待你选择区域。拖动鼠标选中想要保留的部分，或者点击某个窗口来截取整个窗口。在按下按键或点击工具栏按钮之前，不会保存任何内容。",
        "区域确定之后，仍然可以移动它的边缘。按住 Shift 键可以保持比例，按方向键可以让选区每次移动一个点。尺寸会显示在你正在拖动的角旁边。",
    ]
    private static let japanese = [
        "キャプチャ画面はポインタのあるディスプレイに開き、範囲の選択を待ちます。残したい部分をドラッグするか、ウインドウをクリックして全体を撮影してください。キーを押すかツールバーのボタンを選ぶまで、何も保存されません。",
        "範囲を決めた後でも、端を動かすことができます。矢印キーを押すと、選択範囲全体が一ポイントずつ動きます。大きさはドラッグしている角の横に表示されます。",
    ]
    private static let korean = [
        "캡처 창은 포인터가 있는 디스플레이에서 열리고 영역을 선택할 때까지 기다립니다. 남기고 싶은 부분을 드래그하거나 창을 클릭하면 창 전체를 캡처합니다. 키를 누르거나 도구 막대에서 버튼을 고를 때까지 아무것도 저장되지 않습니다.",
    ]
    private static let arabic = [
        "تفتح نافذة الالتقاط على الشاشة التي يوجد عليها المؤشر وتنتظر تحديد منطقة. اسحب فوق الجزء الذي تريد الاحتفاظ به من الشاشة، أو انقر على نافذة لالتقاطها كاملة. لا يُحفظ أي شيء حتى تضغط على مفتاح أو تختار زرًا من شريط الأدوات.",
        "بعد تحديد المنطقة يمكن تحريك حوافها. اضغط على مفاتيح الأسهم لتحريك التحديد كله نقطة واحدة في كل مرة، ويظهر الحجم بجانب الزاوية التي تسحبها.",
    ]
    private static let thai = [
        "หน้าต่างจับภาพจะเปิดบนจอที่มีตัวชี้อยู่และรอให้คุณเลือกพื้นที่ ลากเมาส์คลุมส่วนของหน้าจอที่ต้องการเก็บไว้ หรือคลิกหน้าต่างเพื่อจับภาพทั้งหน้าต่าง",
    ]

    // MARK: - Paragraphs

    func testParagraphsWithAGapBetweenThem() {
        for (name, paragraphs) in [("English", Self.english), ("German", Self.german), ("French", Self.french), ("Russian", Self.russian),
                                   ("Chinese", Self.chinese), ("Japanese", Self.japanese), ("Arabic", Self.arabic)] {
            for width in stride(from: CGFloat(300), through: 540, by: 60) {
                check(paragraphs, Layout(width: width, spacing: 12, isRightToLeft: name == "Arabic"), name)
            }
        }
    }

    func testParagraphsWithAnIndentedFirstLine() {
        for (name, paragraphs) in [("English", Self.english), ("German", Self.german), ("Russian", Self.russian), ("Arabic", Self.arabic)] {
            for width in stride(from: CGFloat(300), through: 540, by: 60) {
                check(paragraphs, Layout(width: width, alignment: .justified, firstLineIndent: 24, isRightToLeft: name == "Arabic"), name)
            }
        }
    }

    /// Only the room left on the last line tells where such a paragraph ends.
    func testParagraphsWithNothingBetweenThem() {
        for width in stride(from: CGFloat(340), through: 580, by: 60) {
            check(["Taking a screenshot", Self.english[0], "Moving the area", Self.english[1]], Layout(width: width), "English")
        }
        // Any character can be the last one of a line here.
        for width in [CGFloat(345), 395, 450, 500] {
            check(Self.chinese, Layout(width: width), "Chinese")
        }
    }

    /// The width of the column shows in the paragraphs around two lines, and
    /// so does whether they are text.
    func testTwoLinesBelowAParagraph() {
        let paragraph: [(CGFloat, String)] = [(0, "The new version records the pointer as well, so you can"), (0, "change its size after the recording.")]
        let text = "The new version records the pointer as well, so you can change its size after the recording."
        XCTAssertEqual(join(lines(paragraph[0], paragraph[1], (0, ""),
                                  (0, "Picture of the capture window"), (0, "by Anna Berg"))),
                       [text, "Picture of the capture window", "by Anna Berg"])
        XCTAssertEqual(join(lines((0, "Capture Area of the Screen"), (0, "Capture Last Area Again"), (0, ""),
                                  (0, "Record Area of the Screen"), (0, "Record Last Area Again"))),
                       ["Capture Area of the Screen", "Capture Last Area Again", "Record Area of the Screen", "Record Last Area Again"])
        // A title that is wider than the text, and a second column.
        let title = OCRTextLine(text: "Taking a screenshot of a window with its shadow", frame: CGRect(x: 0, y: 60, width: 1200, height: 52))
        XCTAssertEqual(join([title] + lines((0, "The capture window opens on the display"), (0, "under the pointer."))),
                       [title.text, "The capture window opens on the display under the pointer."])
        let short = "The size is shown next to the corner you drag."
        for texts in [[Self.english[0], short], [short, Self.english[0]]] {
            let columns = texts.enumerated().flatMap { index, text in
                recognize([text], Layout(width: 230)).map {
                    OCRTextLine(text: $0.text, frame: $0.frame!.offsetBy(dx: CGFloat(540 * index), dy: 0))
                }
            }
            XCTAssertEqual(join(columns), texts)
        }
    }

    /// The end of a sentence can have a bracket or a quotation mark behind it.
    func testLastLineEndingInABracket() {
        XCTAssertEqual(join(lines((0, "To leave the window without a new picture, press the key"),
                                  (0, "Escape. Nothing is kept of it (not even the size of the"),
                                  (0, "area that you had drawn.)"),
                                  (0, "The next capture starts again with an empty window, and"),
                                  (0, "you can draw a new area."))),
                       ["To leave the window without a new picture, press the key Escape. Nothing is kept of it (not even the size of the area that you had drawn.)",
                        "The next capture starts again with an empty window, and you can draw a new area."])
    }

    /// A sign that can't start a line takes the word before it along.
    func testJapaneseLineWithRoomForItsNextWord() {
        check(Self.japanese, Layout(width: 225, spacing: 12), "Japanese")
    }

    func testCenteredText() {
        for width in stride(from: CGFloat(300), through: 480, by: 60) {
            check(Self.english, Layout(width: width, alignment: .center, spacing: 12), "English")
        }
    }

    func testNarrowColumns() {
        for (name, paragraphs) in [("English", Self.english), ("German", Self.german), ("Japanese", Self.japanese)] {
            for width in stride(from: CGFloat(170), through: 230, by: 20) {
                check(paragraphs, Layout(width: width, spacing: 12), name)
            }
        }
        // The picture can also start in the middle of the text.
        let lines = recognize([Self.english[0]], Layout(width: 190))
        for start in 1..<lines.count - 2 where lines[start].text.first!.isLowercase {
            let rest = Array(lines[start...])
            XCTAssertEqual(join(rest), [rest.map(\.text).joined(separator: " ")])
        }
        XCTAssertEqual(join("Bildschirm-", "aufnahme"), "Bildschirmaufnahme")
    }

    func testDividedWords() {
        for (name, paragraphs) in [("English", Self.english), ("German", Self.german), ("French", Self.french)] {
            var hyphens = 0
            for width in stride(from: CGFloat(210), through: 330, by: 30) {
                let layout = Layout(width: width, alignment: .justified, spacing: 12, dividesWords: true)
                hyphens += recognize(paragraphs, layout).filter { $0.text.hasSuffix("-") }.count
                check(paragraphs, layout, name)
            }
            XCTAssertGreaterThan(hyphens, 3, "\(name): the layout divides words")
        }
    }

    /// A break can also hide a space there, which no picture shows. It may get
    /// lost, but none may appear inside a word.
    func testScriptsWithRareSpaces() {
        for (name, text) in [("Korean", Self.korean[0]), ("Thai", Self.thai[0])] {
            // Small steps: at a few widths a long Thai word leaves a lot of room.
            for width in stride(from: CGFloat(240), through: 540, by: 5) {
                let lines = recognize([text], Layout(width: width)), joined = join(lines)
                XCTAssertGreaterThan(lines.count, 1)
                XCTAssertEqual(joined.map { $0.filter { $0 != " " } }, [text.filter { $0 != " " }], "\(name), \(width)")
                if lines.count > 4 {
                    XCTAssertLessThanOrEqual(joined[0].filter { $0 == " " }.count, text.filter { $0 == " " }.count, "\(name), \(width)")
                }
            }
        }
        // Lines of uneven length break between words.
        check(Self.korean, Layout(width: 330, keepsKoreanWords: true), "Korean words")
    }

    /// In German many lines of a text start in uppercase.
    func testNounsAtTheStartOfALine() {
        XCTAssertEqual(join("Das Fenster öffnet sich auf dem Bildschirm unter dem", "Mauszeiger und wartet auf eine Auswahl der Fläche"),
                       "Das Fenster öffnet sich auf dem Bildschirm unter dem Mauszeiger und wartet auf eine Auswahl der Fläche")
        XCTAssertEqual(join("Shows a small preview in the corner of the screen", "Plays a sound when you copy a picture"),
                       "Shows a small preview in the corner of the screen|Plays a sound when you copy a picture")
    }

    /// The two lines of the heading are further apart than those of the text.
    func testHeadingInALargerFont() {
        let title = "How to take a screenshot of one window and share it with your team"
        let heading = recognize([title], Layout(width: 440, font: .systemFont(ofSize: 24)))
        let bottom = heading.map(\.frame!.minY).min()!
        let text = recognize(Self.english, Layout(width: 440, spacing: 12)).map {
            OCRTextLine(text: $0.text, frame: $0.frame!.offsetBy(dx: 0, dy: bottom - 4))
        }
        XCTAssertGreaterThan(heading.count, 1)
        XCTAssertEqual(join(heading + text), [title] + Self.english)

        let label = [OCRTextLine(text: "Edit the Last Capture Again", frame: CGRect(x: 0, y: 40, width: 360, height: 36)),
                     OCRTextLine(text: "opens the newest screenshot in the editor window", frame: CGRect(x: 0, y: 0, width: 396, height: 22))]
        XCTAssertEqual(join(label), label.map(\.text))
    }

    func testLinesFarApartStay() {
        let first = "Shows a small preview in the corner of the screen", second = "after each capture, to drag it into another app"
        XCTAssertEqual(join(first, second, distance: 50), "\(first) \(second)")
        XCTAssertEqual(join(first, second, distance: 90), "\(first)|\(second)")
    }

    /// The box of a short word is a lot wider than its letters.
    func testShortLastLine() {
        let lines = [OCRTextLine(text: "Drag over the part you want to keep, or click on", frame: CGRect(x: 0, y: 40, width: 400, height: 28)),
                     OCRTextLine(text: "it.", frame: CGRect(x: 0, y: 0, width: 28, height: 24))]
        XCTAssertEqual(join(lines), ["Drag over the part you want to keep, or click on it."])
    }

    // MARK: - Lists

    func testListItemsKeepTheirOwnLines() {
        let bullets = ["What is new in this version",
                       "•\tEdit Last Capture opens the newest screenshot again, with its arrows and labels still editable",
                       "•\tRecent Captures shows the picture you clicked, even while a new one is being saved",
                       "•\tRotate turns the picture by 90 degrees"]
        let numbers = ["To record a part of the screen:",
                       "1.\tChoose Record Area from the menu bar icon and drag over the part you want to record.",
                       "2.\tPress the red button. The border stays around the area while the take runs.",
                       "3.\tPress the button again to stop. The take opens in Studio, where you can trim it."]
        let dashes = ["Before the release:",
                      "- run the whole suite on both variants and look at every failure before you go on",
                      "- update the notes, with one line for each change that a user can see",
                      "- tell the team when the build is ready"]
        let arabic = ["لتسجيل جزء من الشاشة:",
                      "١- اختر تسجيل منطقة من قائمة البرنامج ثم اسحب فوق الجزء الذي تريد تسجيله على الشاشة",
                      "٢- اضغط على الزر الأحمر، ويبقى الإطار حول المنطقة طوال مدة التسجيل حتى تتوقف",
                      "٣- اضغط على الزر مرة أخرى"]
        for width in stride(from: CGFloat(260), through: 460, by: 40) {
            check(bullets, Layout(width: width, indent: 14), "bullets")
            check(numbers, Layout(width: width, indent: 18), "numbers")
            check(dashes, Layout(width: width), "dashes")
            check(arabic, Layout(width: width, isRightToLeft: true), "Arabic numbers")
        }
    }

    func testTextBelowAList() {
        XCTAssertEqual(join(lines((0, "• Rotate turns the picture by 90 degrees, and the arrows"),
                                  (24, "and labels that you drew turn with it in the same step"),
                                  (0, "Both can be undone"))),
                       ["• Rotate turns the picture by 90 degrees, and the arrows and labels that you drew turn with it in the same step",
                        "Both can be undone"])
        XCTAssertEqual(join(lines((0, "The editor has two new buttons that turn the picture and"),
                                  (0, "everything on it by ninety degrees:"),
                                  (24, "• Rotate Left turns it against the direction of a clock"),
                                  (0, "Both of them can be undone in one step, like any change"),
                                  (0, "you made before."))),
                       ["The editor has two new buttons that turn the picture and everything on it by ninety degrees:",
                        "• Rotate Left turns it against the direction of a clock",
                        "Both of them can be undone in one step, like any change you made before."])
    }

    /// What starts a list item can also be a part of the text.
    func testNumbersAndDashesInsideAText() {
        check("Die neue Version des Programms erscheint am Dienstag, dem 22. Dezember, und enthält alle Änderungen aus der langen Testphase, die im letzten Sommer begonnen hat und an der viele Nutzer beteiligt waren.", startingALineWith: "22.")
        check("The first version of the capture window was drawn by A. Weber, who also made the icons of the toolbar and all of the pictures in the guide, which you can open from the menu.", startingALineWith: "A.")
        check("On a display with many pixels, the picture of a window is about 1.5 times as wide as the window itself, so other apps can show it larger than it was on your own screen.", startingALineWith: "1.5")
        check("The size is shown next to the corner that you are dragging - it stays there until you let go of the mouse, and it comes back as soon as you move one of the edges again.", startingALineWith: "-")
        // The start of this list is not in the picture.
        let rest = lines((0, "that the window shows the whole list of the recent"),
                         (0, "captures, with the newest one at the top of the list."),
                         (0, "3. Choose the capture that you want to edit again"))
        XCTAssertEqual(join(rest), [rest[0].text + " " + rest[1].text, rest[2].text])
        let start = lines((0, "To record a part of the screen, follow these steps and"),
                          (0, "let go of the mouse when the area has the right size"),
                          (0, "1. Choose Record Area from the menu bar icon"))
        XCTAssertEqual(join(start), [start[0].text + " " + start[1].text, start[2].text])
        let chinese = lines((0, "一、从菜单栏图标中选择录制区域，然后拖动选中"),
                            (0, "想要录制的部分，边框会一直显示在区域周围的"),
                            (0, "二、按下红色按钮开始录制，再按一次就停止"))
        XCTAssertEqual(join(chinese), [chinese[0].text + chinese[1].text, chinese[2].text])
    }

    /// One line of a text can look like code.
    func testCodeInsideAText() {
        for width in stride(from: CGFloat(260), through: 420, by: 40) {
            check(["When the window closes, macshot calls save(path) and waits for the answer. Only then does it tell you that the picture is there, so nothing gets lost when the disk is full."],
                  Layout(width: width), "a call")
        }
    }

    func testLinesThatAreNoParagraphStay() {
        let pages: [[String]] = [
            ["New Window", "New Tab", "Open File…", "Open Recent", "Close Window", "Save Page As…", "Share", "Print…"],
            ["Capture Area", "Capture Full Screen", "Capture Last Area Again", "Edit Last Capture", "Record Area", "Record Full Screen With Microphone"],
            ["Show floating thumbnail", "Hide thumbnail after 5 seconds", "Play a sound when copying", "Remember the last selection", "Open the editor after a capture"],
            ["Neues Fenster", "Neuer Tab", "Datei öffnen …", "Zuletzt benutzt", "Fenster schließen", "Seite sichern unter …"],
            ["新建窗口", "新建标签页", "打开文件", "最近打开", "关闭窗口", "页面另存为"],
            ["在屏幕角落显示预览图", "拷贝到剪贴板时播放声音", "记住上次选中的区域", "截图之后打开编辑窗口"],
            ["一、打开设置窗口并选择截图", "二、点击录制按钮开始录制吧", "三、再按一次按钮停止录制吧"],
            ["点击图标就能打开菜单。", "按下快捷键开始截图。", "拖动边缘来改变大小。"],
            ["نافذة جديدة", "علامة تبويب جديدة", "فتح ملف", "إغلاق النافذة"],
            ["call the dentist", "send Anna the slides", "book the train to Hamburg", "water the plants"],
            ["call the dentist and ask for an earlier appointment", "water the plants", "book the train to Hamburg", "send Anna the slides"],
            ["book the train to Hamburg", "water the plants"],
            ["milk", "eggs", "brown bread", "butter", "olive oil"],
            ["Brown bread", "olive oil", "butter"],
            ["internationalization", "accessibility", "recommendations", "notifications"],
            ["Before the release:", "- run the tests"],
            ["Choose one of these:", "a) the whole screen with the menu bar", "b) a window with or without its shadow", "c) a part of the screen"],
            ["Screenshot 2026-12-22 at 10.41.03.png", "Screenshot 2026-12-22 at 10.42.17.png", "Quarterly report final.pdf", "notes from the call.txt"],
            ["The harbour sleeps beneath the rain,", "The lamps are low along the quay,", "And every boat has dropped its chain", "To dream about the open sea."],
            ["Harbour bridge closed for repairs until spring", "City council votes on new cycle lanes", "Local team wins the final after extra time", "Heavy rain expected in the north this weekend"],
            ["Jonas Weber", "Lindenallee 12", "10115 Berlin", "Germany"],
            ["Anna: are you there?", "Jonas: yes, one second", "Anna: the export is done", "Jonas: great, thanks!"],
            ["Coffee 3.20", "Orange juice 4.50", "Cheese sandwich 6.80", "Total 14.50"],
            ["Privacy", "Settings for this website"],
            // Code, and what commands print.
            ["func shift(_ point: CGPoint) -> CGPoint {", "let dx = scale * offset.x", "let dy = scale * offset.y", "return CGPoint(x: point.x + dx, y: point.y + dy)", "}"],
            ["const picture = await load(path);", "const { width, height } = picture;", "canvas.width = width;", "canvas.height = height;", "context.drawImage(picture, 0, 0);"],
            ["setNeedsDisplay(bounds, in: window)", "layoutToolbars(at: bounds, in: window)", "updateCursor(for: event, in: window)"],
            ["unsigned int count;", "const char *name;", "struct picture *next;"],
            ["export EDITOR=/usr/bin/vim", "export PAGER=/usr/bin/less", "export SHELL=/bin/zsh"],
            ["// Boxes hug their letters, so the heights of", "// equal lines differ a lot, and only the width", "// of the letters tells the size of the text"],
            ["cd ~/Developer/repos/app", "git fetch origin", "git switch -c fix-export", "scripts/run-tests.sh --offline"],
            ["On branch main", "Your branch is up to date with 'origin/main'.", "Changes not staged for commit:", "modified: README.md", "modified: src/app.ts"],
            ["a95b5682 Follow the new name of the repository", "6c50acdc Skip the tests where the model can't run", "b942d44f Fix the findings of the code review", "c0bcc0a2 Add a user guide for daily use"],
            ["main.swift:12:5: error: cannot find 'foo' in scope", "main.swift:19:9: warning: 'count' was never used", "main.swift:31:14: error: missing return"],
            ["-rw-r--r-- 1 anna staff 1240 Dec 22 10:41 notes.txt", "-rw-r--r-- 1 anna staff 88 Dec 21 09:12 todo.txt", "drwxr-xr-x 5 anna staff 160 Dec 22 10:41 build"],
            ["npm warn deprecated glob@7.2.3: old versions have known problems", "npm warn deprecated rimraf@3.0.2: versions before 4 are not supported"],
            ["2026-12-22 10:41:03 INFO server started on port 8080", "2026-12-22 10:41:04 INFO connected to the database", "2026-12-22 10:41:09 WARN slow query, 1240 ms"],
            ["image: registry.example.com/tools/app:latest", "command: run --verbose --port 8080 --name app", "restart: unless-stopped", "environment: production"],
            ["--offline  build the variant without uploads", "--setup  create the signing identity first", "--build-only  build but do not install"],
            ["macshot/UI/Editor/OpenEditorIdentity.swift", "macshot/UI/Editor/QuarterTurn.swift", "macshot/UI/Overlay/OverlayView+SavedSettings.swift"],
            ["index.html 12 KB today", "app.js 140 KB yesterday", "style.css 8 KB yesterday"],
            ["https://example.com/guide/editor", "https://example.com/guide/recording", "https://example.com/guide/history"],
        ]
        for page in pages {
            for font in [NSFont.systemFont(ofSize: 13), NSFont(name: "Times New Roman", size: 14)!, NSFont(name: "Menlo", size: 12)!] {
                for lineHeight in [1.2, 2] {
                    XCTAssertEqual(join(recognize(page, Layout(font: font, lineHeight: lineHeight))), page, font.fontName)
                }
            }
        }
    }

    // MARK: - What takes the place of a break

    /// Two lines of one paragraph.
    private func join(_ first: String, _ second: String, words: String = "", distance: CGFloat = 40) -> String {
        join([OCRTextLine(text: first, frame: CGRect(x: 0, y: distance, width: 400, height: 28)),
              OCRTextLine(text: second, frame: CGRect(x: 0, y: 0, width: 400 * CGFloat(second.count) / CGFloat(first.count), height: 28))],
             words: words).joined(separator: "|")
    }

    func testHyphensAtTheEndOfALine() {
        XCTAssertEqual(join("When the window loses its connec-", "tion, macshot tries again", words: "connection"),
                       "When the window loses its connection, macshot tries again")
        XCTAssertEqual(join("To go on without the mouse, press a key on the key-", "board", words: "key board keyboard"),
                       "To go on without the mouse, press a key on the keyboard")
        XCTAssertEqual(join("This is one of the more well-", "known ways to do it", words: "well known"),
                       "This is one of the more well-known ways to do it")
        XCTAssertEqual(join("The bridge is on the road between the airport and Baden-", "Baden, a few minutes from here"),
                       "The bridge is on the road between the airport and Baden-Baden, a few minutes from here")
        XCTAssertEqual(join("The list has one name on each line, and the file is UTF-", "8 text"),
                       "The list has one name on each line, and the file is UTF-8 text")
        XCTAssertEqual(join("Diese Seite nennt alle Vor-", "und Nachteile der neuen Ansicht"),
                       "Diese Seite nennt alle Vor- und Nachteile der neuen Ansicht")
        XCTAssertEqual(join("The page has a soft hy\u{AD}", "phen in the middle", words: "hy phen"),
                       "The page has a soft hyphen in the middle")
        XCTAssertEqual(join("Choose Record Area from the menu bar icon –", "and then draw the area"),
                       "Choose Record Area from the menu bar icon – and then draw the area")
        XCTAssertEqual(join("Nothing is saved until you press a key or ", " choose a button in the toolbar"),
                       "Nothing is saved until you press a key or choose a button in the toolbar")
    }

    func testAddressesStayWhole() {
        XCTAssertEqual(join("See https://example.com/guide/editor/", "rotate-and-crop.html for the whole list of buttons"),
                       "See https://example.com/guide/editor/rotate-and-crop.html for the whole list of buttons")
        XCTAssertEqual(join("See https://example.com/guide/two-", "columns.html for the whole list", words: "two columns"),
                       "See https://example.com/guide/two-columns.html for the whole list")
        XCTAssertEqual(join("See https://example.com/guide/edi", "tor/rotate-and-crop.html for more"),
                       "See https://example.com/guide/editor/rotate-and-crop.html for more")
        XCTAssertEqual(join("The pictures are in ~/Library/Containers/mac", "shot/recordings, one folder for each"),
                       "The pictures are in ~/Library/Containers/macshot/recordings, one folder for each")
        // The next word is not a part of it, and can have signs of its own.
        XCTAssertEqual(join("All the buttons are at https://example.com/guide/editor", "with a picture of each"),
                       "All the buttons are at https://example.com/guide/editor with a picture of each")
        XCTAssertEqual(join("All the buttons are at https://example.com/guide", "(screenshots included), with a picture of each one"),
                       "All the buttons are at https://example.com/guide (screenshots included), with a picture of each one")
        // A link alone, cut after any character as a terminal does.
        for start in ["https://example", "www.example"] {
            let link = start + ".com/guide/editor/how-to-turn-a-picture/by-ninety-degrees-to-the-left-or-right"
            for length in [43, 45, 46, 60] {
                let pieces = stride(from: 0, to: link.count, by: length).map { String(link.dropFirst($0).prefix(length)) }
                XCTAssertEqual(join(pieces.enumerated().map { index, text in
                    OCRTextLine(text: text, frame: CGRect(x: 0, y: -38 * index, width: 14 * text.count, height: 30))
                }), [link], "\(length) characters a line")
            }
        }
    }

    /// Chinese has no spaces, but some writers put one next to Latin words.
    func testSpacesBetweenScripts() {
        for space in ["", " "] {
            let text = "打开设置之后，点击\(space)Capture\(space)标签页，就能看到所有的选项。按住\(space)Shift\(space)键可以保持比例，按\(space)Return\(space)键就能保存图片，按\(space)Escape\(space)键会取消。"
            for width in stride(from: CGFloat(200), through: 420, by: 20) { check([text], Layout(width: width), "spaces: \(!space.isEmpty)") }
        }
    }

    /// Joining changes breaks and nothing else.
    func testEmptyLinesAndTypedLinesStay() {
        let lines = recognize(Self.english, Layout(width: 400, spacing: 12))
        let typed = [OCRTextLine(text: "  my own note,", frame: nil), OCRTextLine(text: "", frame: nil), OCRTextLine(text: "over two lines", frame: nil)]
        XCTAssertEqual(join(typed + lines), ["  my own note,", "", "over two lines"] + Self.english)
        XCTAssertEqual(join([]), [])
        XCTAssertEqual(join([OCRTextLine(text: "a box without a size", frame: .zero), OCRTextLine(text: "and another", frame: .zero)]).count, 2)
    }

    // MARK: - Pictures

    func testTextInTwoColumns() {
        let lines = recognized("""
            32 516 410 24 The capture window opens on the
            32 475 470 32 display under the pointer and waits for
            30 438 474 29 a selection. Drag across the part of the
            32 398 418 28 screen you want to keep, or click a
            32 360 408 30 window to take all of it. Nothing is
            32 324 474 26 saved until you press a key or choose a
            32 286 255 30 button in the toolbar.
            32 224 468 35 Once the area is set, its edges can still
            32 194 398 26 be moved. Hold Shift to keep the
            32 152 468 28 proportions, or press the arrow keys to
            27 118 483 27 nudge the whole selection by one point
            574 512 462 30 at a time. The size is shown next to the
            572 474 260 30 corner you are dragging.
            """)
        XCTAssertEqual(join(lines), Self.english, "the second paragraph goes on in the next column")

        let left = recognize([Self.english[0]], Layout(width: 230))
        let right = recognize([Self.english[1]], Layout(width: 230)).map { OCRTextLine(text: $0.text, frame: $0.frame!.offsetBy(dx: 540, dy: 0)) }
        XCTAssertEqual(join(left + right), Self.english, "the next column starts with a new paragraph")
    }

    func testTableCellsStay() {
        let lines = recognized("""
            32 204 74 29 Name
            30 146 170 33 Small capture
            32 94 166 30 Wide capture
            30 35 128 33 Recording
            346 202 60 30 Size
            344 146 92 34 1.2 MB
            348 92 70 32 4 MB
            346 36 106 36 87.5 MB
            552 205 100 26 Created
            550 147 78 33 Today
            551 94 123 28 Yesterday
            552 40 100 28 Monday
            """)
        for lines in [lines, lines.map({ OCRTextLine(text: $0.text.lowercased(), frame: $0.frame) })] {
            XCTAssertEqual(join(lines), lines.map(\.text))
        }
    }

    func testAHeadingAndItsParagraph() {
        let lines = recognized("""
            32 524 380 38 Taking a screenshot
            31 463 850 35 The capture window opens on the display under the pointer and
            31 411 854 41 waits for a selection. Drag across the part of the screen you want
            30 364 848 36 to keep, or click a window to take all of it. Nothing is saved until
            23 313 661 43 you press a key or choose a button in the toolbar.
            36 242 298 40 Moving the area
            28 180 826 36 Once the area is set, its edges can still be moved. Hold Shift to
            28 129 865 40 keep the proportions, or press the arrow keys to nudge the whole
            28 82 814 40 selection by one point at a time. The size is shown next to the
            32 38 326 30 corner you are dragging.
            """)
        XCTAssertEqual(join(lines), ["Taking a screenshot", Self.english[0], "Moving the area", Self.english[1]])
    }

    func testACenteredDialog() {
        let lines = recognized("""
            50 182 426 31 Do you want to save the changes
            192 147 141 25 you made?
            40 102 442 22 Your changes will be lost if you don't save
            58 70 406 22 them. You can still open the last saved
            132 38 261 25 version from the history.
            """)
        XCTAssertEqual(join(lines), ["Do you want to save the changes you made?",
                                     "Your changes will be lost if you don't save them. You can still open the last saved version from the history."])
    }
}
