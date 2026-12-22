#if VIDEO_EDITOR_PROBE
import AppKit

/// Commands of `scripts/probe-video-editor.sh` for how a video looks.
extension VideoEditorWindowController {
    /// - Returns: nil for a command that isn't one of these.
    func probeLooks(_ command: String, _ args: [String]) -> String? {
        let doc = editorDocument!, library = VideoLookPresets.standard
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        let on = args.first == "on"
        func look(_ change: (inout VideoLook) -> Void) -> String {
            doc.edit([.render]) { change(&$0.look) }
            inspector.rebuildInPlace()
            return "ok \(command) \(args.joined(separator: " "))"
        }
        switch command {
        case "panel-snapshot":
            // The whole panel, the part scrolled out of sight included.
            guard let content = inspector.subviews.lazy.compactMap({ $0 as? NSScrollView }).first?.documentView else { return "no panel" }
            return probePicture(of: content, named: args.first ?? "panel")
        case "panel-scroll":
            guard let scroll = inspector.subviews.lazy.compactMap({ $0 as? NSScrollView }).first else { return "no panel" }
            // Without a number it only says where the panel is.
            if !args.isEmpty { scroll.contentView.scroll(to: NSPoint(x: 0, y: number(0))) }
            scroll.reflectScrolledClipView(scroll.contentView)
            return "panel-scroll \(scroll.contentView.bounds.minY)"
        case "sheet-snapshot":
            guard let content = window?.attachedSheet?.contentView else { return "no sheet" }
            return probePicture(of: content.superview ?? content, named: args.first ?? "sheet")
        case "sheet-press":
            // The sheet's nth button from the default one.
            guard let sheet = window?.attachedSheet, let content = sheet.contentView else { return "no sheet" }
            func buttons(in view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
            let titled = buttons(in: content).filter { !$0.title.isEmpty }
            guard let button = titled.first(where: { $0.title == args.joined(separator: " ") }) else { return "no button in \(titled.map(\.title))" }
            button.performClick(nil)
            return "pressed \(button.title)"
        case "sheet-type":
            guard let editor = window?.attachedSheet?.firstResponder as? NSTextView else { return "nothing to type in" }
            editor.selectAll(nil)
            editor.insertText(args.joined(separator: " "), replacementRange: editor.selectedRange())
            return "typed \(editor.string)"
        case "look-menu":
            // look-menu [title…]: runs that item, or lists them all.
            let menu = inspector.lookMenu()
            func items(_ menu: NSMenu, _ path: String) -> [(String, NSMenuItem)] {
                menu.items.filter { !$0.isSeparatorItem }.flatMap { item in
                    [(path + item.title, item)] + (item.submenu.map { items($0, path + item.title + " > ") } ?? [])
                }
            }
            let all = items(menu, ""), wanted = args.joined(separator: " ")
            guard !wanted.isEmpty else { return "look-menu " + all.map { $0.1.isEnabled ? $0.0 : "(\($0.0))" }.joined(separator: " | ") }
            guard let item = all.first(where: { $0.0 == wanted })?.1, let owner = item.menu else { return "no item \(wanted)" }
            owner.performActionForItem(at: owner.index(of: item))
            return "look-menu ran \(wanted)"
        case "look-apply":
            guard let preset = library.preset(named: args.joined(separator: " ")) else { return "no look" }
            doc.applyLook(preset)
            inspector.rebuildInPlace()
        case "look-start": library.starting = library.preset(named: args.joined(separator: " "))
        case "look-export":
            guard args.count > 1, let preset = library.preset(named: args[1...].joined(separator: " ")) else { return "no look" }
            inspector.writeLook(preset, to: URL(fileURLWithPath: args[0]))
        case "look-import": inspector.readLook(from: URL(fileURLWithPath: args.joined(separator: " ")))
        case "look-state":
            let applied = doc.appliedPreset(in: library.all())
            return "looks=\(library.all().map(\.name)) applied=\(applied?.name ?? "none") changed=\(applied.map(doc.hasChangedLook(from:)) ?? false) "
                + "starting=\(library.starting?.name ?? "last") autozoom=\(VideoEditorDocument.autoZoomsNewRecordings) placed=\(doc.project.placedZoomsOnOpen) "
                + "zooms=\(doc.project.zooms.count) undo=\(doc.canUndo) status=\(topBar.statusLabel.stringValue)"
        case "open-take":
            // As after the next recording: this editor closes and another take opens.
            window?.close()
            VideoEditorWindowController.open(url: URL(fileURLWithPath: args.joined(separator: " ")), deleteOnClose: false)
        case "auto-zoom-new": VideoEditorDocument.autoZoomsNewRecordings = on
        case "sides":
            return look { $0.frame.paddingSides = args.count < 4 ? nil : VideoFramePadding(top: number(0), left: number(1), bottom: number(2), right: number(3)) }
        case "gradient-own":
            return look { look in
                look.frame.background.kind = .gradient
                look.frame.background.customGradient = look.frame.background.customGradient
                    ?? VideoCustomGradient(like: BeautifyRenderer.styles[VideoGradientCatalog.styleIndex(for: look.frame.background.gradientID)])
                look.frame.background.gradientID = VideoCustomGradient.id
                if let kind = args.first.flatMap(VideoCustomGradient.Kind.init(rawValue:)) { look.frame.background.customGradient?.kind = kind }
                if args.count > 1 { look.frame.background.customGradient?.angle = number(1) }
            }
        case "shadow-size": return look { $0.frame.shadowSize = number(0) }
        case "edge":
            return look { look in
                look.frame.border = true
                look.frame.borderWidth = number(0)
                if args.count > 3 { look.frame.borderColor = VideoRGBA(number(1), number(2), number(3)) }
            }
        case "click-look":
            return look { look in
                look.cursor.clickSize = number(0)
                look.cursor.clickOpacity = number(1)
                look.cursor.clickDuration = number(2)
            }
        case "click-color": return look { $0.cursor.clickColor = VideoRGBA(number(0), number(1), number(2), 0.9) }
        case "right-click-color": return look { $0.cursor.rightClickColor = args.count < 3 ? nil : VideoRGBA(number(0), number(1), number(2), 0.9) }
        case "pointer-keeps-size": return look { $0.cursor.keepsSizeWhenZooming = on }
        case "colors": doc.edit([.render]) { $0.color = VideoColorAdjustment(brightness: number(0), contrast: number(1), saturation: number(2)) }
        case "fades": doc.edit([.render]) { $0.fadeIn = number(0); $0.fadeOut = number(1) }
        case "settings-snapshot":
            // The Recording tab of the real Settings window.
            let settings = SettingsWindowController()
            guard let content = settings.window?.contentView else { return "no settings" }
            guard let tab = settings.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "recording" }), let action = tab.action else { return "no tab" }
            NSApp.sendAction(action, to: tab.target, from: tab)
            return probePicture(of: content, named: args.first ?? "settings")
        default: return nil
        }
        return "ok \(command) \(args.joined(separator: " "))"
    }

    private func probePicture(of view: NSView, named name: String) -> String {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "no picture" }
        view.cacheDisplay(in: view.bounds, to: rep)
        let folder = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
        // Panels have no background of their own. Drawing a bitmap rep replaces
        // what is there, transparent parts included, unless told otherwise.
        let picture = NSImage(size: view.bounds.size)
        picture.lockFocus()
        VideoEditorStyle.panel.setFill()
        NSRect(origin: .zero, size: view.bounds.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: view.bounds.size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: false, hints: nil)
        picture.unlockFocus()
        guard let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return "no picture" }
        return (try? png.write(to: url)) == nil ? "not written" : "picture \(url.path) \(view.bounds.size)"
    }
}
#endif
