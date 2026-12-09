import AppKit
import XCTest
@testable import Fast

@MainActor
final class WelcomeImportButtonTests: XCTestCase {
    func testVisibleImportButtonDoesNotWaitForGeometryObservation() throws {
        _ = NSApplication.shared
        let chrome = WelcomeChromeView()
        let window = NSWindow(contentRect: CGRect(x: -8000, y: -8000, width: 1180, height: 780),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = chrome
        defer { window.contentView = nil; window.close() }
        chrome.show(WelcomeChrome(words: WelcomeWords(primary: "Bring from Dia", quiet: "Start Fresh")), animated: false)
        chrome.bringButton(after: 0, reduced: true, animated: false)
        chrome.layoutSubtreeIfNeeded()
        // A press can arrive in the same turn as the footer's first layout,
        // before SwiftUI delivers onGeometryChange to its separate measure.
        let local = CGPoint(x: 1180 - WelcomeChromeView.corner - 20,
                            y: 780 - WelcomeChromeView.corner - WelcomeChromeView.side / 2)
        XCTAssertNotNil(chrome.hitTest(chrome.convert(local, to: chrome.superview)))
        let empty = CGPoint(x: 1180 - WelcomeChromeView.corner - WelcomeChromeView.room + 5, y: local.y)
        XCTAssertNil(chrome.hitTest(chrome.convert(empty, to: chrome.superview)), "The empty footer must not swallow stage clicks")
        chrome.dropButton()
        XCTAssertNil(chrome.hitTest(chrome.convert(local, to: chrome.superview)))
    }

    func testImportButtonReceivesClicksAfterBrowserCountsChange() throws {
        _ = NSApplication.shared
        let chrome = WelcomeChromeView()
        let screen = try XCTUnwrap(TestScreen.screen)
        let window = NSWindow(contentRect: CGRect(origin: screen.visibleFrame.origin, size: CGSize(width: 1180, height: 780)),
                              styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.contentView = chrome
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        chrome.bringButton(after: 0, reduced: true, animated: false)
        var presses = 0
        chrome.actions.primary = { presses += 1 }
        for name in ["Dia", "Chrome", "Dia"] {
            chrome.show(WelcomeChrome(words: WelcomeWords(frame: .chapter, title: "Make it yours.",
                                                          primary: "Bring from \(name)", quiet: "Start Fresh")), animated: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            chrome.layoutSubtreeIfNeeded()
            let cluster = chrome.cluster(in: chrome)
            XCTAssertGreaterThan(cluster.width, 0)
            // The primary control is the trailing 36-point-high plate.
            for inset: CGFloat in [6, 20, 50] {
                let point = chrome.convert(CGPoint(x: cluster.maxX - inset, y: cluster.midY), to: chrome.superview)
                XCTAssertNotNil(chrome.hitTest(point), "\(name), \(cluster), inset \(inset)")
            }
            let location = chrome.convert(CGPoint(x: cluster.maxX - 30, y: cluster.midY), to: nil)
            let before = presses
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(presses, before + 1, "\(name): a real dispatched click must invoke import exactly once")
        }
    }
}
