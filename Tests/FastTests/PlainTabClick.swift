import AppKit
import Testing
@testable import Fast

/// A direct tapTab call has no AppKit-dispatched mouse event of its own.
/// Give pick and the double-click clock the event this test means, as the
/// existing sidebar context-menu fixture does, then restore the old one.
/// Nothing is posted to the desktop and the real keyboard is left alone.
@MainActor
func plainTabClick(_ tab: Tab, in browser: Browser, at timestamp: TimeInterval = 1) throws {
    let app = NSApplication.shared
    let setter = NSSelectorFromString("_setCurrentEvent:")
    try #require(app.responds(to: setter))
    let previous = app.currentEvent
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero,
        modifierFlags: [], timestamp: timestamp, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 0))
    app.perform(setter, with: event)
    defer { app.perform(setter, with: previous) }
    try #require(app.currentEvent === event)
    browser.tapTab(tab)
}
