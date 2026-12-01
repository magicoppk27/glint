import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

/// GLINT_PRESENT_TEST=<dir>: checks the presenting tools and writes their snapshots to <dir>.
/// Launch through LaunchServices so Glint's own permissions apply:
/// `open -W -n --env GLINT_PRESENT_TEST=/tmp/p --stdout /tmp/p.txt /Applications/Glint.app`
@MainActor
enum DebugPresent {
    static func run(into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let saved = Prefs.d.stringArray(forKey: "presentingOn")
        Presenter.shared.turnOffAll()
        Task { @MainActor in
            await haloTest(dir)
            await hotkeyReleaseTest()
            await lensTest(dir)
            await drawTest(dir)
            await keysTest(dir)
            Presenter.shared.turnOffAll()
            Prefs.d.set(saved, forKey: "presentingOn")
            print("PRESENT done")
            NSApp.terminate(nil)
        }
    }

    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("PRESENT \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    // MARK: Halo

    static func haloTest(_ dir: String) async {
        let hk = HotkeyStore.shared
        check("halo default shortcut", hk.label(.present(.halo)) == "⌃⌥C", hk.label(.present(.halo)))
        print("PRESENT info shortcut-conflicts=\(hk.failed.sorted())")

        Presenter.shared.set(.halo, true)
        await wait(0.3)
        let panel = NSApp.windows.first { $0.identifier == GlintChrome.id && $0.level == .presenting }
        check("halo shows", CursorHalo.shared.isShowing && panel != nil)
        if let panel {
            let m = NSEvent.mouseLocation
            let d = hypot(panel.frame.midX - m.x, panel.frame.midY - m.y)
            check("halo centered on pointer", d < 1.5, "off by \(d)")
            check("halo is click-through", panel.ignoresMouseEvents)
        }
        check("halo remembered", Prefs.d.stringArray(forKey: "presentingOn") == ["halo"])

        // Left out of Glint's captures.
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), let panel {
            let excluded = CaptureService.chromeWindows(in: content).contains { $0.windowID == CGWindowID(panel.windowNumber) }
            check("halo excluded from captures", excluded)
        } else {
            check("halo excluded from captures", false, "no Screen Recording")
        }

        // Snapshots of the three states over a light and a dark backdrop.
        let st = CursorHalo.shared.state
        for (name, press) in [("idle", HaloState.Press.none), ("left", .left), ("right", .right)] {
            st.press = press
            for dark in [false, true] {
                let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
                w.contentView = NSHostingView(rootView: HaloView(state: st)
                    .frame(width: 200, height: 200)
                    .background(dark ? Color(white: 0.12) : Color(white: 0.96)))
                w.orderFront(nil)
                await wait(0.35)
                DebugSnapshot.save(w, "\(dir)/halo-\(name)-\(dark ? "dark" : "light").png")
                w.orderOut(nil)
            }
        }
        st.press = .none

        Presenter.shared.turnOffAll()
        await wait(0.1)
        check("turn off all hides halo", !CursorHalo.shared.isShowing && Prefs.d.stringArray(forKey: "presentingOn") == [])
    }

    // MARK: Zoom Lens

    static func lensTest(_ dir: String) async {
        let f = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let mid = ZoomLens.crop(mouse: CGPoint(x: 500, y: 250), display: f, lens: 200, zoom: 2)
        let corner = ZoomLens.crop(mouse: CGPoint(x: 0, y: 0), display: f, lens: 200, zoom: 2)
        let second = ZoomLens.crop(mouse: CGPoint(x: 1500, y: 250), display: f.offsetBy(dx: 1000, dy: 0), lens: 200, zoom: 2)
        check("lens crop math", mid == CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2) && corner.origin == .zero && second == mid,
              "\(mid) \(corner) \(second)")

        let lens = ZoomLens.shared
        lens.keyDown(); await wait(0.05); lens.keyUp()
        await wait(1.5)
        check("lens tap opens", lens.isShowing && Presenter.shared.isOn(.lens))
        check("lens receives frames", lens.framesShown > 10, "\(lens.framesShown) frames in 1.5 s")
        let panel = NSApp.windows.first { $0.identifier == GlintChrome.id && $0.sharingType == .none && $0.isVisible }
        check("lens leaves itself out", panel.map { lens.excludedWindowIDs.contains(CGWindowID($0.windowNumber)) } ?? false,
              "excluded=\(lens.excludedWindowIDs)")
        if let img = lens.snapshot() {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/lens-view.png"))
            check("lens snapshot", img.width > 50, "\(img.width)x\(img.height) px")
        } else { check("lens snapshot", false) }
        let before = Prefs.d.object(forKey: "lensZoom")
        Prefs.d.set(4.0, forKey: "lensZoom"); await wait(0.1)
        Prefs.d.set(before, forKey: "lensZoom")
        lens.keyDown(); await wait(0.05); lens.keyUp()
        await wait(0.2)
        check("lens second tap closes", !lens.isShowing && !Presenter.shared.isOn(.lens))

        lens.keyDown(); await wait(0.6)
        let heldOpen = lens.isShowing
        lens.keyUp(); await wait(0.2)
        check("lens hold peeks, release closes", heldOpen && !lens.isShowing)
    }

    // MARK: Draw on screen

    static func drawTest(_ dir: String) async {
        let keys = ["drawTool", "drawColor", "drawSize"]
        let saved = keys.map { Prefs.d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { Prefs.d.set(v, forKey: k) } }

        Presenter.shared.set(.draw, true)
        await wait(0.3)
        let d = ScreenDraw.shared
        guard let m = d.model, let panel = d.panels.first(where: { ($0 as? DrawPanel)?.model === m }),
              let canvas = panel.contentView as? CanvasView, let screen = panel.screen else {
            check("draw opens", false); return
        }
        check("draw opens", panel.frame == screen.frame && panel.isKeyWindow && panel.identifier != GlintChrome.id,
              "key=\(panel.isKeyWindow) frame=\(panel.frame)")
        check("draw covers every display", d.panels.count == NSScreen.screens.count
              && NSScreen.screens.allSatisfy { s in d.panels.contains { $0.frame == s.frame && $0.isVisible } },
              "\(d.panels.count) surfaces, \(NSScreen.screens.count) displays")
        let toolbar = NSApp.windows.first { $0.identifier == GlintChrome.id && $0.contentView is NSHostingView<DrawToolbar> }
        check("draw toolbar is chrome", toolbar?.isVisible == true && (toolbar?.frame.width ?? 0) > 600, "\(toolbar?.frame ?? .zero)")
        if let toolbar { DebugSnapshot.save(toolbar, "\(dir)/draw-toolbar.png") }

        func mouse(_ type: NSEvent.EventType, _ p: CGPoint, shift: Bool = false) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: panel.frame.height - p.y), modifierFlags: shift ? .shift : [],
                               timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ tool: Tool, _ a: CGPoint, _ b: CGPoint) {
            m.tool = tool
            canvas.mouseDown(with: mouse(.leftMouseDown, a))
            for i in 1...8 { let t = CGFloat(i) / 8; canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))) }
            canvas.mouseUp(with: mouse(.leftMouseUp, b))
        }
        // Points in top-left view coordinates, away from the toolbar at the bottom.
        let o = CGPoint(x: screen.frame.width * 0.2, y: screen.frame.height * 0.2)
        m.colorIndex = 0
        drag(.arrow, o, CGPoint(x: o.x + 300, y: o.y + 160))
        drag(.pen, CGPoint(x: o.x, y: o.y + 260), CGPoint(x: o.x + 260, y: o.y + 300))
        m.colorIndex = 5
        drag(.stepBox, CGPoint(x: o.x + 380, y: o.y + 60), CGPoint(x: o.x + 620, y: o.y + 220))
        canvas.commitText()
        let kinds = m.annotations.map { "\($0.kind)" }
        check("draw tools make shapes", kinds == ["arrow", "pen", "rect", "counter"], "\(kinds)")
        if let a = m.annotations.first {
            check("draw maps points to pixels", abs(a.start.x - o.x * m.scale) < 1 && abs(a.start.y - o.y * m.scale) < 1,
                  "\(a.start) vs \(o) × \(m.scale)")
        }
        canvas.display()
        await wait(0.2)

        // The drawing is in Glint's captures; the toolbar is not.
        if let f = try? await CaptureService.shared.freeze([screen]).first {
            let s = f.scale
            let crop = CGRect(x: (o.x - 40) * s, y: (o.y - 70) * s, width: 760 * s, height: 420 * s).integral
            if let img = f.image.cropping(to: crop) {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(dir)/draw-captured.png"))
            }
            let rep = NSBitmapImageRep(cgImage: f.image)
            let mid = CGPoint(x: (o.x + 150) * s, y: (o.y + 80) * s) // on the arrow's shaft
            let c = rep.colorAt(x: Int(mid.x), y: Int(mid.y))?.usingColorSpace(.sRGB)
            check("drawing appears in captures", (c?.redComponent ?? 0) > 0.8 && (c?.greenComponent ?? 1) < 0.4, "\(c?.hexString ?? "nil")")
        } else { check("drawing appears in captures", false, "no capture") }

        // Another monitor: the toolbar follows, the style is shared, Clear All empties every screen.
        if let other = d.panels.first(where: { $0 !== panel }) as? DrawPanel, let om = other.model {
            other.makeKey()
            await wait(0.2)
            let followed = d.model === om && (toolbar.map { other.frame.intersects($0.frame) } ?? false)
            check("toolbar follows the screen you draw on", followed)
            om.colorIndex = 3
            om.tool = .rect
            await wait(0.1)
            check("style shared by every screen", m.colorIndex == 3 && m.tool == .rect)
            om.annotations = [Annotation(kind: .rect, start: .zero, end: CGPoint(x: 20, y: 20), color: .red, width: 2)]
            panel.makeKey()
            await wait(0.2)
            check("toolbar comes back", d.model === m)
        } else {
            print("PRESENT SKIP multi-monitor checks — one display")
        }
        m.undo()
        check("draw undo (box + step is one step)", m.annotations.count == 2)
        d.clearAll()
        check("draw clear (every screen)", d.panels.allSatisfy { (($0 as? DrawPanel)?.model?.annotations.isEmpty) ?? true })
        d.setClickThrough(true)
        check("draw click-through", panel.ignoresMouseEvents)
        d.setClickThrough(false)

        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        m.selectedID = nil
        canvas.keyDown(with: esc)
        await wait(0.1)
        check("esc stops drawing", !d.isShowing && !Presenter.shared.isOn(.draw) && toolbar?.isVisible == false)

        // Its display goes away (unplugged, slept): the panel ends up off every screen.
        func openOffScreen() async -> NSWindow? {
            Presenter.shared.set(.draw, true)
            await wait(0.3)
            for p in d.panels { p.setFrame(p.frame.offsetBy(dx: 100_000, dy: 0), display: false) }
            return d.panels.first
        }
        _ = await openOffScreen()
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        await wait(0.1)
        check("draw ends when its display goes away", !d.isShowing && !Presenter.shared.isOn(.draw))
        _ = await openOffScreen() // and if the notice never came, the shortcut brings it back instead of turning it off unseen
        Presenter.shared.toggle(.draw)
        await wait(0.3)
        check("shortcut reopens a lost drawing", d.isVisible && Presenter.shared.isOn(.draw))
        Presenter.shared.set(.draw, false)
    }

    // MARK: Keystrokes

    static func keysTest(_ dir: String) async {
        let t0 = Date()
        var log = KeystrokeLog()
        log.add("h", combo: false, at: t0)
        log.add("i", combo: false, at: t0.addingTimeInterval(0.3))
        log.add("⌘K", combo: true, at: t0.addingTimeInterval(0.4))
        log.add("⌘K", combo: true, isRepeat: true, at: t0.addingTimeInterval(0.5))
        log.add("x", combo: false, at: t0.addingTimeInterval(0.6))
        check("keys merge typing, repeat holds chip", log.entries.map(\.text) == ["hi", "⌘K", "x"], "\(log.entries.map(\.text))")
        for i in 0..<6 { log.add("⌘\(i)", combo: true, at: t0.addingTimeInterval(0.7)) }
        check("keys keep last \(KeystrokeLog.maxEntries)", log.entries.map(\.text) == ["⌘2", "⌘3", "⌘4", "⌘5"])
        _ = log.prune(at: t0.addingTimeInterval(0.7 + KeystrokeLog.lifetime + 0.1))
        check("keys fade after \(KeystrokeLog.lifetime) s", log.entries.isEmpty)
        let d1 = KeystrokeLog.describe(keyCode: kVK_ANSI_K, flags: [.maskCommand, .maskShift], characters: "K", plain: "k")
        let d2 = KeystrokeLog.describe(keyCode: kVK_Return, flags: [], characters: "\r", plain: "\r")
        let d3 = KeystrokeLog.describe(keyCode: kVK_Space, flags: [], characters: " ", plain: " ")
        check("keys formatting", d1 == ("⇧⌘K", true) && d2 == ("↩", true) && d3 == (" ", false), "\(d1) \(d2) \(d3)")

        print("PRESENT info inputMonitoring=\(Keystrokes.hasPermission)")
        guard Keystrokes.hasPermission else { print("PRESENT SKIP keys overlay — Input Monitoring not granted yet"); return }
        Presenter.shared.set(.keys, true)
        check("keys overlay on", Keystrokes.shared.isShowing)
        // Events are handed to the overlay directly, never posted, so nothing types into the front app.
        let src = CGEventSource(stateID: .privateState)
        let keys: [(Int, CGEventFlags)] = [(kVK_ANSI_G, []), (kVK_ANSI_O, []), (kVK_ANSI_S, .maskCommand), (kVK_Return, [])]
        for (code, flags) in keys {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: true)!
            e.flags = flags
            Keystrokes.shared.handle(.keyDown, e)
        }
        let texts = Keystrokes.shared.model.log.entries.map(\.text)
        check("keys overlay shows events", texts == ["go", "⌘S", "↩"], "\(texts)")
        await wait(0.4)
        if let p = NSApp.windows.first(where: { $0.identifier == GlintChrome.id && $0.contentView is NSHostingView<KeystrokeView> }) {
            DebugSnapshot.save(p, "\(dir)/keys.png")
        }
        await wait(KeystrokeLog.lifetime + 0.5)
        check("keys overlay clears itself", Keystrokes.shared.model.log.entries.isEmpty)
        Presenter.shared.set(.keys, false)
    }

    // MARK: Real clicks

    /// GLINT_DRAW_CLICK_TEST=1: posts a real drag (needs Accessibility) onto the drawing surface, over the empty
    /// title bar of Glint's Home window, so a click that leaks through can't touch another app.
    static func drawClickTest() {
        Task { @MainActor in
            await wait(1.5)
            HomeWindow.show()
            await wait(0.5)
            guard let home = HomeWindow.window, AXIsProcessTrusted() else { print("CLICK FAIL setup ax=\(AXIsProcessTrusted())"); NSApp.terminate(nil); return }
            let mouse = NSEvent.mouseLocation
            let p = CGPoint(x: home.frame.midX - 60, y: home.frame.maxY - 14) // Cocoa coordinates
            let primaryH = NSScreen.screens[0].frame.height
            func cg(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: primaryH - q.y) }
            CGWarpMouseCursorPosition(cg(p))
            await wait(0.2)
            Presenter.shared.set(.draw, true)
            await wait(0.5)
            guard let m = ScreenDraw.shared.model else { print("CLICK FAIL no draw"); NSApp.terminate(nil); return }
            m.tool = .pen
            let panel = NSApp.windows.first { $0 is DrawPanel }
            print("CLICK info panel alpha=\(panel?.backgroundColor.alphaComponent ?? -1) ignores=\(panel?.ignoresMouseEvents ?? true) key=\(panel?.isKeyWindow ?? false) level=\(panel?.level.rawValue ?? 0)")
            let hit = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)
            print("CLICK info windowAtPoint=\(hit) drawPanel=\(panel?.windowNumber ?? -1) home=\(home.windowNumber)")
            let src = CGEventSource(stateID: .hidSystemState)
            func post(_ t: CGEventType, _ q: CGPoint) {
                CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: cg(q), mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            post(.leftMouseDown, p)
            for i in 1...10 { await wait(0.02); post(.leftMouseDragged, CGPoint(x: p.x + CGFloat(i) * 12, y: p.y)) }
            post(.leftMouseUp, CGPoint(x: p.x + 120, y: p.y))
            await wait(0.4)
            print("CLICK \(m.annotations.count == 1 ? "PASS" : "FAIL") real drag drew \(m.annotations.count) shape(s)")
            Presenter.shared.set(.draw, false)
            CGWarpMouseCursorPosition(cg(mouse))
            NSApp.terminate(nil)
        }
    }

    /// GLINT_CLOSE_TEST=1: real clicks on the close button of Home, the editor and Settings, several rounds.
    static func closeTest() {
        Task { @MainActor in
            await wait(1.5)
            guard AXIsProcessTrusted() else { print("CLOSE FAIL no accessibility"); NSApp.terminate(nil); return }
            let mouse = NSEvent.mouseLocation
            let primaryH = NSScreen.screens[0].frame.height
            func cg(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: primaryH - q.y) }
            let src = CGEventSource(stateID: .hidSystemState)
            func click(_ q: CGPoint) async {
                CGWarpMouseCursorPosition(cg(q))
                await wait(0.15)
                CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: cg(q), mouseButton: .left)?.post(tap: .cghidEventTap)
                await wait(0.05)
                CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: cg(q), mouseButton: .left)?.post(tap: .cghidEventTap)
                await wait(0.6)
            }
            func tryClose(_ name: String, _ w: NSWindow?) async {
                guard let w, let b = w.standardWindowButton(.closeButton) else { print("CLOSE FAIL \(name) no window"); return }
                let inWin = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
                let p = w.convertPoint(toScreen: inWin)
                let hitView = w.contentView?.superview?.hitTest(w.contentView!.superview!.convert(inWin, from: nil))
                let top = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)
                print("CLOSE info \(name) hit=\(hitView.map { String(describing: type(of: $0)) } ?? "nil") topWindow=\(top == w.windowNumber) enabled=\(b.isEnabled)")
                await click(p)
                print("CLOSE \(w.isVisible ? "FAIL" : "PASS") \(name)")
            }
            if ProcessInfo.processInfo.environment["GLINT_CLOSE_TEST"] == "capture" {
                // The real flow: a capture opens the editor, then its close button is clicked.
                for round in 1...6 {
                    let area = round > 3
                    let before = EditorWindowController.open.count
                    if area {
                        AppController.shared.run(.area)
                        await wait(1.5)
                        let c = CGPoint(x: NSScreen.withMouse.frame.midX, y: NSScreen.withMouse.frame.midY)
                        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: cg(c), mouseButton: .left)?.post(tap: .cghidEventTap)
                        for i in 1...10 { await wait(0.02); CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: cg(CGPoint(x: c.x + CGFloat(i) * 40, y: c.y - CGFloat(i) * 30)), mouseButton: .left)?.post(tap: .cghidEventTap) }
                        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: cg(CGPoint(x: c.x + 400, y: c.y - 300)), mouseButton: .left)?.post(tap: .cghidEventTap)
                    } else {
                        AppController.shared.run(.fullscreen)
                    }
                    await wait(2)
                    guard EditorWindowController.open.count > before, let w = EditorWindowController.open.last?.window else { print("CLOSE FAIL \(area ? "area" : "screen") \(round): no editor"); continue }
                    let others = NSApp.windows.filter { $0.isVisible && $0 !== w && $0.level.rawValue > w.level.rawValue }.map { "\(type(of: $0)) lvl=\($0.level.rawValue) alpha=\($0.alphaValue) ignores=\($0.ignoresMouseEvents) \($0.frame)" }
                    _ = others
                    if let f = w.contentView?.superview { print("CLOSE order \(round): " + f.subviews.map { "\(String(describing: type(of: $0)).prefix(30))" }.joined(separator: " < ")) }
                    await tryClose("\(area ? "area" : "screen") capture \(round)", w)
                }
                CGWarpMouseCursorPosition(cg(mouse))
                print("CLOSE done")
                NSApp.terminate(nil)
                return
            }
            // Rounds: plain; Glint in the background (Finder in front); after a click inside the window.
            func background() async {
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
                await wait(0.8)
            }
            func clickInside(_ w: NSWindow?) async {
                guard let w else { return }
                await click(CGPoint(x: w.frame.minX + 120, y: w.frame.maxY - 140))
            }
            for round in 1...3 {
                print("CLOSE round \(round) \(["plain", "background", "after inside click"][round - 1])")
                HomeWindow.show()
                await wait(0.8)
                if round == 2 { await background() }
                if round == 3 { await clickInside(HomeWindow.window) }
                await tryClose("home", HomeWindow.window)
                if let f = try? await CaptureService.shared.freeze([NSScreen.withMouse]).first {
                    EditorWindowController.show(Shot(image: f.image, scale: f.scale))
                    await wait(0.8)
                    if round == 2 { await background() }
                    if round == 3 { await clickInside(EditorWindowController.open.last?.window) }
                    await tryClose("editor", EditorWindowController.open.last?.window)
                }
                NSApp.activate(ignoringOtherApps: true)
                if let app = NSApp.mainMenu?.items.first?.submenu, let i = app.items.firstIndex(where: { $0.keyEquivalent == "," }) { app.performActionForItem(at: i) }
                await wait(1.2)
                let settings = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
                if round == 2 { await background() }
                if round == 3 { await clickInside(settings) }
                await tryClose("settings", settings)
            }
            CGWarpMouseCursorPosition(cg(mouse))
            print("CLOSE done")
            NSApp.terminate(nil)
        }
    }

    /// GLINT_DRAW_KEY_TEST=1: presses the real Draw on Screen shortcut and checks that drawing opens.
    static func drawKeyTest() {
        Task { @MainActor in
            await wait(1.5)
            guard let hk = HotkeyStore.shared.hotkey(.present(.draw)) else { print("KEY FAIL no shortcut"); NSApp.terminate(nil); return }
            print("KEY info shortcut=\(hk.display) failed=\(HotkeyStore.shared.failed.sorted())")
            let src = CGEventSource(stateID: .hidSystemState)
            var flags: CGEventFlags = []
            if hk.modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
            if hk.modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
            if hk.modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
            if hk.modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(hk.keyCode), keyDown: down)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
                await wait(0.1)
            }
            await wait(0.6)
            print("KEY \(ScreenDraw.shared.isShowing ? "PASS" : "FAIL") shortcut opens drawing")
            Presenter.shared.set(.draw, false)
            NSApp.terminate(nil)
        }
    }

    // MARK: Hotkeys

    /// Posts a real key press and release (needs Accessibility) and checks both handlers fire.
    static func hotkeyReleaseTest() async {
        var down = 0, up = 0, seen = 0
        let mods = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        let ok = HotKeyCenter.shared.register(keyCode: UInt32(kVK_ANSI_J), modifiers: mods, id: 190, onRelease: { up += 1 }) { down += 1 }
        guard ok, AXIsProcessTrusted() else { check("hotkey press + release", false, "register=\(ok) ax=\(AXIsProcessTrusted())"); return }
        let mon = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { _ in seen += 1 }
        let src = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_J), keyDown: isDown)
            e?.flags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
            e?.post(tap: .cghidEventTap)
            await wait(0.2)
        }
        await wait(0.3)
        if let mon { NSEvent.removeMonitor(mon) }
        print("PRESENT info keyEventsSeen=\(seen)")
        HotKeyCenter.shared.unregister(190...190)
        check("hotkey press + release", down == 1 && up == 1, "down=\(down) up=\(up)")
    }
}
