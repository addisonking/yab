import AppKit
import Testing
@testable import Fast

@MainActor
struct ChromiumFullscreenPlaceholderTests {
    @Test func aClickOnThePlaceholderGivesTheScreenBack() throws {
        var exits = 0
        let stand = ChromiumFullscreenPlaceholder(frame: NSRect(x: 0, y: 0, width: 400, height: 300)) { exits += 1 }
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 200, y: 150),
                                                     modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        stand.mouseDown(with: click)
        #expect(exits == 1)
        // The browser window may be behind: its first click still counts.
        #expect(stand.acceptsFirstMouse(for: click))
    }

    @Test func voiceOverCanPressItToo() {
        var exits = 0
        let stand = ChromiumFullscreenPlaceholder(frame: NSRect(x: 0, y: 0, width: 400, height: 300)) { exits += 1 }
        #expect(stand.accessibilityRole() == .button)
        #expect(stand.accessibilityLabel() == ChromiumFullscreenPlaceholder.words)
        #expect(stand.accessibilityPerformPress())
        #expect(exits == 1)
    }

    /// Both stages lay out their own subviews, so nothing resizes the
    /// placeholder for them: each places it again from its layout.
    @Test func placingAgainAfterTheStageGrowsCoversTheNewRoom() {
        let stage = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        stage.autoresizesSubviews = false
        let stand = ChromiumFullscreenPlaceholder(frame: stage.bounds) {}
        stand.place(in: stage, frame: stage.bounds)
        stage.setFrameSize(NSSize(width: 900, height: 600))
        #expect(stand.frame.size == NSSize(width: 400, height: 300))
        stand.place(in: stage, frame: stage.bounds)
        #expect(stand.frame == stage.bounds)
        #expect(stage.subviews.filter { $0 === stand }.count == 1)
    }

    /// Showing another tab clears the stage; the lent tab shown again, with
    /// its page still in full screen, gets its placeholder back.
    @Test func aStageClearedForAnotherTabGetsItBack() {
        let stage = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        stage.autoresizesSubviews = false
        let other = NSView(frame: stage.bounds)
        let stand = ChromiumFullscreenPlaceholder(frame: stage.bounds) {}
        stand.place(in: stage, frame: stage.bounds)
        stand.removeFromSuperview()
        stage.addSubview(other)
        other.removeFromSuperview()
        stand.place(in: stage, frame: stage.bounds)
        #expect(stand.superview === stage)
        #expect(stand.frame == stage.bounds)
    }

    @Test func itGoesAboveThePageItStandsFor() {
        let stage = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let page = NSView(frame: stage.bounds), band = NSView(frame: stage.bounds)
        stage.addSubview(page)
        stage.addSubview(band)
        let stand = ChromiumFullscreenPlaceholder(frame: stage.bounds) {}
        stand.place(in: stage, frame: page.frame, above: page)
        #expect(stage.subviews.map { ObjectIdentifier($0) } == [page, stand, band].map { ObjectIdentifier($0) })
    }
}
