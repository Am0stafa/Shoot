import AppKit
import XCTest

/// Everything that happens on a screen, in an order nobody chose: pages that
/// scroll, jump and fade into each other, windows that open, move and close,
/// menus, a pointer, and someone who types. Some of the lines are private.
///
/// The same number always makes the same film.
nonisolated struct RandomFilm {
    static let size = CGSize(width: 640, height: 400), fps = 30.0

    struct Page: @unchecked Sendable {
        /// Private texts and where they are on the page.
        let secrets: [(text: String, rect: CGRect)]
        let height: CGFloat
        let shown: CGImage, hidden: CGImage
    }

    /// One thing on screen, on top of the ones before it.
    struct Layer: Equatable {
        var page: Int
        var rect = CGRect(origin: .zero, size: RandomFilm.size)
        var scroll: CGFloat = 0
        var alpha: CGFloat = 1
        /// Only this much of the page's first secret has been typed.
        var typed: Int?
    }

    struct Frame {
        var layers: [Layer]
        var pointer: CGPoint?
        /// What went on, to find it again.
        var event = ""
    }

    private(set) var pages: [Page] = [], frames: [Frame] = []

    // MARK: Making one

    private struct Dice {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func number(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func one<T>(of values: [T]) -> T { values[number(0...values.count - 1)] }
        mutating func isTrue(_ percent: Int) -> Bool { number(0...99) < percent }
    }

    init(_ seed: Int, length: Int = 180) {
        var dice = Dice(state: UInt64(bitPattern: Int64(seed)) &* 0x2545_F491_4F6C_DD1D)
        for index in 0..<5 { pages.append(Self.page(index, &dice)) }
        pages.append(Self.menu(&dice))
        pages.append(Self.field(&dice))
        var layers = [Layer(page: 0)], scrolls = [Int: CGFloat](), pointer: CGPoint?, towards = CGPoint.zero
        let menu = 5, field = 6
        func add(_ event: String, _ shown: [Layer], to frames: inout [Frame], _ dice: inout Dice) {
            if var at = pointer {
                at.x += towards.x
                at.y += towards.y
                pointer = CGRect(origin: .zero, size: Self.size).insetBy(dx: -30, dy: -30).contains(at) ? at : nil
            } else if dice.isTrue(2) {
                pointer = CGPoint(x: dice.number(0...600), y: dice.number(0...380))
                towards = CGPoint(x: dice.number(-12...12), y: dice.number(-8...8))
            }
            frames.append(Frame(layers: shown, pointer: pointer, event: event))
        }
        func limit(_ layer: Layer) -> CGFloat { max(0, pages[layer.page].height - layer.rect.height) }
        while frames.count < length {
            let top = layers.count - 1
            switch dice.number(0...13) {
            case 0...2:
                for _ in 0..<dice.number(1...40) { add("rest", layers, to: &frames, &dice) }
            case 3...5:
                let speed = CGFloat(dice.one(of: [1, 2, 3, 5, 8, 13, 24, 26, 37, 60, 90, 130, 250])) * (dice.isTrue(65) ? 1 : -1), which = dice.number(0...top)
                for _ in 0..<dice.number(2...25) {
                    layers[which].scroll = min(limit(layers[which]), max(0, layers[which].scroll + speed))
                    add("scroll \(which) by \(Int(speed))", layers, to: &frames, &dice)
                }
            case 6:
                layers[top].scroll = CGFloat(dice.number(0...Int(limit(layers[top]))))
                add("jump \(top)", layers, to: &frames, &dice)
            case 7, 8:
                // Another page in the same window, all at once or by and by.
                let from = layers[top]
                scrolls[from.page] = from.scroll
                var to = from
                to.page = dice.number(0...4)
                to.scroll = min(limit(to), scrolls[to.page] ?? CGFloat(dice.number(0...200)))
                let steps = dice.isTrue(50) ? 1 : dice.number(2...14)
                for step in 1..<max(2, steps) where steps > 1 {
                    var over = to
                    over.alpha = CGFloat(step) / CGFloat(steps)
                    add("fade to \(to.page)", layers + [over], to: &frames, &dice)
                }
                layers[top] = to
                add("page \(to.page)", layers, to: &frames, &dice)
            case 9, 10:
                guard layers.count < 3 else { continue }
                var window = Layer(page: dice.number(0...4), rect: CGRect(x: dice.number(-60...340), y: dice.number(0...200), width: dice.number(240...420), height: dice.number(120...260)))
                window.scroll = CGFloat(dice.number(0...300))
                switch dice.number(0...2) {
                case 0: break
                case 1:
                    let steps = dice.number(2...8)
                    for step in 1..<steps {
                        var coming = window
                        coming.alpha = CGFloat(step) / CGFloat(steps)
                        add("window fades in", layers + [coming], to: &frames, &dice)
                    }
                default:
                    let speed = CGFloat(dice.one(of: [4, 9, 17, 40, 70])) * (dice.isTrue(50) ? 1 : -1)
                    var coming = window
                    coming.rect.origin.x = speed > 0 ? -window.rect.width : 640
                    while (window.rect.minX - coming.rect.minX) * speed > 0 {
                        add("window slides in by \(Int(speed))", layers + [coming], to: &frames, &dice)
                        coming.rect.origin.x += speed
                    }
                    window = coming
                }
                layers.append(window)
                add("window", layers, to: &frames, &dice)
            case 11:
                guard top > 0 else { continue }
                if dice.isTrue(50) {
                    let by = CGPoint(x: dice.number(-17...17), y: dice.number(-9...9))
                    for _ in 0..<dice.number(3...25) {
                        layers[top].rect.origin.x += by.x
                        layers[top].rect.origin.y += by.y
                        add("drag by \(Int(by.x)), \(Int(by.y))", layers, to: &frames, &dice)
                    }
                } else {
                    let gone = layers.removeLast(), steps = dice.isTrue(50) ? 1 : dice.number(2...8)
                    for step in 1..<max(2, steps) where steps > 1 {
                        var going = gone
                        going.alpha = 1 - CGFloat(step) / CGFloat(steps)
                        add("window fades out", layers + [going], to: &frames, &dice)
                    }
                    add("window closes", layers, to: &frames, &dice)
                }
            case 12:
                let open = Layer(page: menu, rect: CGRect(x: dice.number(0...460), y: dice.number(0...260), width: 170, height: 120))
                for _ in 0..<dice.number(2...40) { add("menu", layers + [open], to: &frames, &dice) }
            default:
                var form = Layer(page: field, rect: CGRect(x: dice.number(0...300), y: dice.number(0...330), width: 330, height: 60))
                let text = pages[field].secrets[0].text, slowness = dice.number(1...4)
                for frame in 0..<(text.count * slowness) {
                    form.typed = frame / slowness
                    add("typing", layers + [form], to: &frames, &dice)
                }
                form.typed = nil
                for _ in 0..<dice.number(4...30) { add("typed", layers + [form], to: &frames, &dice) }
                guard dice.isTrue(50) else { continue }
                for left in (0..<text.count).reversed() {
                    form.typed = left
                    add("deleting", layers + [form], to: &frames, &dice)
                }
            }
        }
    }

    private static func page(_ index: Int, _ dice: inout Dice) -> Page {
        let isList = dice.isTrue(40), isDark = dice.isTrue(30), lineHeight = CGFloat(dice.one(of: [20, 24, 26, 31])), size = CGFloat(dice.one(of: [12, 13, 15, 18]))
        let names = ["jane.roe", "omar", "li.wei", "ana.silva", "user1", "user2", "sales", "k.novak"], places = ["example.com", "example.org", "mail.test", "company4.test"]
        var secrets: [Int: (String, String)] = [:]
        let lines = 45
        for line in 0..<lines where isList || dice.isTrue(6) {
            let before = isList ? "" : dice.one(of: ["Contact ", "From: ", "Please write to ", ""])
            secrets[line] = (before, "\(dice.one(of: names))\(dice.isTrue(50) ? String(dice.number(1...99)) : "")@\(dice.one(of: places))")
        }
        return draw(lines: (0..<lines).map { line in
            if let (before, secret) = secrets[line] { return (before, secret, isList ? "    \(dice.number(1...28)) May    active" : " as soon as you can") }
            return ((0..<dice.number(3...8)).map { _ in dice.one(of: ["report", "the", "of", "Monday", "table", "results", "are", "ready", "in", "every", "and", "number", "\(dice.number(1...999))"]) }.joined(separator: " "), nil, "")
        }, lineHeight: lineHeight, size: size, isDark: isDark)
    }

    private static func menu(_ dice: inout Dice) -> Page {
        draw(lines: ["Open", "Open in a window", "Copy", "Move to the archive", "Delete"].map { ($0, nil, "") }, lineHeight: 22, size: 13, isDark: false, paper: 0.88)
    }

    private static func field(_ dice: inout Dice) -> Page {
        draw(lines: [("Your address:", nil, ""), ("", "maria\(dice.number(10...99))@example.net", "")], lineHeight: 26, size: 15, isDark: false, paper: 0.94)
    }

    private static func draw(lines: [(before: String, secret: String?, after: String)], lineHeight: CGFloat, size: CGFloat, isDark: Bool, paper: CGFloat? = nil) -> Page {
        let height = CGFloat(lines.count) * lineHeight + 8, ink = isDark ? NSColor(white: 0.9, alpha: 1) : NSColor.black
        var secrets: [(text: String, rect: CGRect)] = []
        func image(_ showing: Bool) -> CGImage {
            let context = SecretPage.context(Int(RandomFilm.size.width), Int(height))
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: paper ?? (isDark ? 0.12 : 1), in: context)
            for (index, line) in lines.enumerated() {
                var at = CGPoint(x: 14, y: CGFloat(index) * lineHeight + 4)
                Sheet.write(line.before, at: at, size: size, ink: ink, in: context)
                at.x += Sheet.width(line.before, size: size)
                if let secret = line.secret {
                    if showing {
                        Sheet.write(secret, at: at, size: size, ink: ink, in: context)
                        secrets.append((secret, Sheet.rect(secret, at: at, size: size)))
                    }
                    at.x += Sheet.width(secret, size: size)
                }
                Sheet.write(line.after, at: at, size: size, ink: ink, in: context)
            }
            return context.makeImage()!
        }
        let shown = image(true)
        return Page(secrets: secrets, height: height, shown: shown, hidden: image(false))
    }

    // MARK: Showing it

    func draw(_ index: Int, showing: Bool, in context: CGContext) {
        let frame = frames[index]
        Sheet.fill(CGRect(origin: .zero, size: Self.size), gray: 0.4, in: context)
        for layer in frame.layers {
            let page = pages[layer.page]
            func flipped(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: CGFloat(context.height) - rect.maxY, width: rect.width, height: rect.height) }
            context.saveGState()
            context.clip(to: flipped(layer.rect))
            context.setAlpha(layer.alpha)
            context.interpolationQuality = .none
            let place = CGRect(x: layer.rect.minX, y: layer.rect.minY - layer.scroll, width: CGFloat(page.shown.width), height: page.height)
            context.draw(showing && layer.typed == nil ? page.shown : page.hidden, in: flipped(place))
            if showing, let typed = layer.typed, typed > 0 {
                let secret = page.secrets[0]
                context.clip(to: flipped(CGRect(x: place.minX, y: place.minY, width: secret.rect.minX + 1 + Sheet.width(String(secret.text.prefix(typed))), height: place.height)))
                context.draw(page.shown, in: flipped(place))
            }
            context.restoreGState()
        }
        if let pointer = frame.pointer {
            Sheet.fill(CGRect(x: pointer.x, y: pointer.y, width: 12, height: 18), gray: 1, in: context)
            Sheet.fill(CGRect(x: pointer.x + 2, y: pointer.y + 2, width: 8, height: 14), gray: 0, in: context)
        }
    }

    /// A private text in a frame, whether all of it can be read there or only some of it
    /// shows.
    struct Secret {
        /// Where it belongs: a window, its page, and the text on it.
        let key: String, text: String
        /// All of it, and the part that isn't cut off.
        let rect: CGRect, inSight: CGRect
        /// Every letter of it.
        let isReadable: Bool
        let line: ScreenReaderStub.Line, isStrong: Bool
    }

    func secrets(_ index: Int) -> [Secret] {
        guard frames.indices.contains(index) else { return [] }
        let frame = frames[index], screen = CGRect(origin: .zero, size: Self.size)
        var result: [Secret] = []
        for (depth, layer) in frame.layers.enumerated() where layer.alpha > 0 {
            let page = pages[layer.page], isFading = depth + 1 < frame.layers.count && frame.layers[depth + 1].rect == layer.rect
            let above = frame.layers[(depth + 1)...].filter { !(isFading && $0.rect == layer.rect && $0.alpha < 0.45) }.map(\.rect)
                + (frame.pointer.map { [CGRect(origin: $0, size: CGSize(width: 12, height: 18))] } ?? [])
            for (number, secret) in page.secrets.enumerated() {
                var text = secret.text, rect = secret.rect.offsetBy(dx: layer.rect.minX, dy: layer.rect.minY - layer.scroll)
                if let typed = layer.typed {
                    text = String(text.prefix(typed))
                    rect.size.width = Sheet.width(text) + 2
                }
                let part = rect.intersection(layer.rect).intersection(screen)
                guard !text.isEmpty, !part.isNull, part.width > 0, part.height > 0 else { continue }
                let line = ScreenReaderStub.Line(text: text, rect: rect, window: layer.rect.intersection(screen), above: above), isStrong = layer.alpha > 0.55
                let isReadable = isStrong && text.count >= 6 && line.legible().count == text.count
                result.append(Secret(key: "\(depth) page \(layer.page) text \(number)", text: text, rect: rect, inSight: part, isReadable: isReadable, line: line, isStrong: isStrong))
            }
        }
        return result
    }

    /// What can be read in a frame.
    func lines(_ index: Int) -> [ScreenReaderStub.Line] {
        secrets(index).filter(\.isStrong).map(\.line)
    }
}
