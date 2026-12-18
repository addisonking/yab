import AppKit
import SwiftUI
import Testing
@testable import Fast

/// Register 2913: the page's top right is the page's. The corner every
/// notice comes out of (App.notices: CornerNotices and the copy offer) lies
/// over the page in its own hosting view; at rest, and after a notice has
/// been said and gone (the zoom "110%" of #3178), no point of that corner may
/// hit-test to anything but the page. It came back twice: a hover region the
/// tucked-away notice kept at its resting place (#1055, #1238, 0.51.0).
@MainActor
struct PageCornerPressTests {
    /// The page's top right that the real-pointer probe clicks
    /// (evals/top-right-clicks/check.py), in points from the corner.
    private static let grid: [(dx: CGFloat, dy: CGFloat)] = [5, 25, 45, 75].flatMap { dy in
        [5, 45, 85, 125, 195].map { (dx: CGFloat($0), dy: CGFloat(dy)) }
    }

    /// The macOS 15 half of the guard, which the hit test above can't be on
    /// macOS 26 and 27: there SwiftUI keeps a hover outside
    /// `.allowsHitTesting(up)` out of hit testing anyway, and on macOS 15 it
    /// took the page's presses. So in each view that waits tucked away over
    /// the page's top right, every hover and gesture comes before the
    /// modifier that turns its hit testing off at rest.
    @Test(arguments: [("Toast.swift", "struct Notice: View"), ("PageCopy.swift", "struct CopyPill: View")])
    func theCornerHoverIsInsideItsHitTesting(file: String, view: String) throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Fast")
        let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
        let start = try #require(text.range(of: view))
        let bodyStart = try #require(text.range(of: "var body: some View", range: start.upperBound..<text.endIndex))
        let gate = try #require(text.range(of: ".allowsHitTesting(up)", range: bodyStart.upperBound..<text.endIndex),
                                "\(view) turns its hit testing off at rest")
        let rest = text[gate.upperBound...]
        let bodyEnd = rest.range(of: "\n    }\n")?.lowerBound ?? rest.endIndex
        let after = rest[..<bodyEnd]
        for taker in [".onHover", ".onTapGesture", ".gesture(", ".simultaneousGesture(", ".noticeFling(", ".onContinuousHover", ".contentShape("] {
            #expect(!after.contains(taker), "\(view): \(taker) after .allowsHitTesting(up) takes the page's presses at rest on macOS 15 (register 2913)")
        }
    }

    @Test func theCornerAtRestTakesNoPressMeantForThePage() throws {
        guard let screen = TestScreen.screen else { return }
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        let size = NSSize(width: 900, height: 600)
        // As in the window (App.notices over the stage): the page is an
        // AppKit view inside the same SwiftUI tree, the corner over it.
        let page = NSView(frame: NSRect(origin: .zero, size: size))
        let content = NSHostingView(rootView: ZStack(alignment: .topTrailing) {
            Plate(view: page)
            CornerNotices(browser: browser, tab: browser.active, top: 0)
            CopyPill(browser: browser, copier: browser.pageCopy, active: browser.activeID, top: 0)
        }
        .frame(width: size.width, height: size.height))
        content.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: screen.frame.minX + 80, y: screen.frame.minY + 80, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func misses(_ when: String) -> [String] {
            Self.grid.compactMap { at in
                let point = NSPoint(x: size.width - at.dx, y: size.height - at.dy)
                let hit = content.hitTest(point)
                return hit === page ? nil : "\(when) at -\(at.dx),\(at.dy): \(hit.map { String(describing: type(of: $0)) } ?? "nothing")"
            }
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        #expect(misses("at rest").isEmpty, "\(misses("at rest"))")

        // While a notice is up its plate is its own...
        browser.announce("110%", mark: "plus.magnifyingglass")
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let plate = NSPoint(x: size.width - 40, y: size.height - Notice.side / 2)
        #expect(content.hitTest(plate) !== page, "the notice up takes its own presses")

        // ...and once it has gone, the page has its corner back: no later
        // than its way out, which is well under a second.
        // Its own timer is a main-queue block, which can't run while this
        // test holds the main queue: put it away as that timer does.
        browser.toaster.dismiss()
        let gone = Date()
        while !misses("after a notice").isEmpty, Date().timeIntervalSince(gone) < 4 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let held = Date().timeIntervalSince(gone)
        #expect(misses("after a notice").isEmpty, "\(misses("after a notice")) still \(held) s after the notice went")
        #expect(held < 1, "the corner was the notice's for \(held) s after it went")
    }

    /// The page: an AppKit view that takes every press it is given.
    private struct Plate: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
