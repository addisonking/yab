import AppKit
import Testing
@testable import Fast

/// The keys that go to another tab or open the field leave a page's own
/// full screen first (register 939). A window already in macOS full screen
/// lends itself to a Chromium page's (ChromiumFullscreen), so those keys
/// come from the browser window itself: ⇧⌘] there chose the next tab under
/// the video, which went on covering the window.
@MainActor
struct PageFullScreenKeysTests {
    private func window() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
    }

    @Test func aTabKeyInThePagesOwnFullScreenWindowLeavesItFirst() {
        let lent = window()
        #expect(ContentView.leavesFullScreenFirst(.nextTab, from: lent, page: lent, immersed: true))
        #expect(ContentView.leavesFullScreenFirst(.newTab, from: lent, page: lent, immersed: true))
    }

    @Test func aTabKeyInAFullScreenWindowItsChromiumPageIsDrawnOverLeavesItFirst() {
        let browser = window()
        for action: Shortcut.Action in [.nextTab, .previousTab, .tab1, .tab9, .recentTab, .recentTabReverse, .newTab, .openAddress] {
            #expect(ContentView.leavesFullScreenFirst(action, from: browser, page: browser, immersed: true))
        }
    }

    @Test func aPageInItsTabOrAKeyFromAnotherWindowLeavesNothing() {
        let browser = window(), lent = window()
        #expect(!ContentView.leavesFullScreenFirst(.nextTab, from: browser, page: browser, immersed: false))
        #expect(!ContentView.leavesFullScreenFirst(.nextTab, from: browser, page: lent, immersed: true))
        #expect(!ContentView.leavesFullScreenFirst(.nextTab, from: nil, page: nil, immersed: true))
    }

    /// Two browser windows: the key pressed again in one, seen first by the
    /// other's monitor, is still let by in its own once, and only once, so
    /// a page that kept the screen past the wait is not asked again.
    @Test func theKeyPressedAgainIsLetByInItsOwnWindowWhicheverMonitorSeesItFirst() {
        let pressed = window(), other = window()
        ContentView.replayed = ContentView.Replay(code: 30, time: 12.5, window: pressed)
        defer { ContentView.replayed = nil }
        #expect(ContentView.letsReplayBy(30, at: 12.5, in: other))
        #expect(ContentView.letsReplayBy(30, at: 12.5, in: pressed))
        #expect(!ContentView.letsReplayBy(30, at: 12.5, in: pressed))
        #expect(!ContentView.letsReplayBy(30, at: 12.5, in: other))
    }

    @Test func aNewPressOfTheSameKeyIsNotTakenForTheOneMadeAgain() {
        let pressed = window()
        ContentView.replayed = ContentView.Replay(code: 30, time: 12.5, window: pressed)
        defer { ContentView.replayed = nil }
        #expect(!ContentView.letsReplayBy(30, at: 13.1, in: pressed))
        #expect(!ContentView.letsReplayBy(33, at: 12.5, in: pressed))
    }

    @Test func otherKeysStayWithThePage() {
        let browser = window()
        #expect(!ContentView.leavesFullScreenFirst(.closeTab, from: browser, page: browser, immersed: true))
        #expect(!ContentView.leavesFullScreenFirst(nil, from: browser, page: browser, immersed: true))
    }
}
