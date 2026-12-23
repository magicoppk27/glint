import AppKit

/// GLINT_SCROLL_TEST=<dir>: scroll-captures a real window of gray rows, several times, and checks that Glint's
/// own purple (dashed frame, control bar) never lands in the picture. Needs Accessibility; leave the mouse alone.
/// Launch through LaunchServices: `open -W -n --env GLINT_SCROLL_TEST=/tmp/s --stdout /tmp/s.out /Applications/Glint.app`
@MainActor
enum DebugScroll {
    private static let extraHeight: CGFloat = 700 // how far each page scrolls

    static func run(into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let savedDirection = Prefs.d.object(forKey: "scrollHorizontal")
        let mouse = NSEvent.mouseLocation
        Task { @MainActor in
            await DebugDesign.wait(1.5)
            Prefs.d.set(false, forKey: "scrollHorizontal")
            let screen = NSScreen.withMouse, vf = screen.visibleFrame
            // The full-height region leaves no room outside it, so the control bar sits on top of the content.
            let regions = [("small", CGRect(x: vf.midX - 300, y: vf.midY - 200, width: 600, height: 400)),
                           ("full", CGRect(x: vf.midX - 300, y: vf.minY + 2, width: 600, height: vf.height - 4))]
            for (name, region) in regions {
                for round in 1...2 { await capture("\(name)-\(round)", region, on: screen, into: dir) }
            }
            Prefs.d.set(savedDirection, forKey: "scrollHorizontal")
            CGWarpMouseCursorPosition(CGPoint(x: mouse.x, y: NSScreen.screens[0].frame.height - mouse.y))
            print("SCROLL done")
            NSApp.terminate(nil)
        }
    }

    private static func capture(_ name: String, _ region: CGRect, on screen: NSScreen, into dir: String) async {
        let w = pageWindow(region)
        await DebugDesign.wait(0.5)
        var result: CGImage?
        ScrollSession.start(screen: screen, local: region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)) { img, _ in result = img }
        for _ in 0..<200 where result == nil { await DebugDesign.wait(0.1) }
        w.orderOut(nil)
        guard let img = result else { ScrollSession.active?.cancel(); print("SCROLL FAIL \(name) no image"); return }
        try? ImageStore.write(img, scale: 1, to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        let purple = purplePixels(img)
        let expected = Int((region.height + extraHeight) * screen.backingScaleFactor)
        print("SCROLL \(purple == 0 ? "PASS" : "FAIL") \(name) purplePixels=\(purple)")
        print("SCROLL \(abs(img.height - expected) <= 4 ? "PASS" : "FAIL") \(name) height=\(img.height) expected=\(expected)")
    }

    private static func pageWindow(_ region: CGRect) -> NSWindow {
        let w = NSWindow(contentRect: region, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = .floating
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: region.size))
        scroll.verticalScrollElasticity = .none
        scroll.documentView = GrayPage(frame: CGRect(x: 0, y: 0, width: region.width, height: (region.height + extraHeight)))
        w.contentView = scroll
        w.orderFrontRegardless()
        return w
    }

    private static func purplePixels(_ img: CGImage) -> Int {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.bindMemory(to: UInt8.self, capacity: w * h * 4) else { return -1 }
        // The page is gray, so any clear color cast is Glint's.
        return (0..<(w * h)).reduce(0) { n, i in n + (Int(p[i * 4 + 2]) - Int(p[i * 4 + 1]) > 40 ? 1 : 0) }
    }

    /// Black-on-white numbered rows with gray blocks of varying width, so every scroll offset is unique.
    private final class GrayPage: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            dirtyRect.fill()
            for i in 0..<Int(bounds.height / 40) {
                let y = CGFloat(i * 40)
                NSColor(white: 0.3 + CGFloat(i % 7) / 12, alpha: 1).setFill()
                NSRect(x: 20 + CGFloat((i * 37) % 150), y: y + 8, width: 40 + CGFloat((i * 53) % 120), height: 24).fill()
                NSAttributedString(string: "Row \(i) — \(i * 7919)", attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
                    .draw(at: CGPoint(x: 360, y: y + 8))
            }
        }
    }
}
