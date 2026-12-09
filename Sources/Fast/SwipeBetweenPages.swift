import AppKit

/// "Swipe between pages" as macOS keeps it: one switch in System Settings ›
/// Trackpad, another in › Mouse, each for its own device.
///
/// `NSEvent.isSwipeTrackingFromScrollEventsEnabled` answers for the device
/// of `NSApp.currentEvent` (AppKit 27, disassembled: `_NSScrollDeviceTypeForEvent`
/// on the current event, the mouse's switch for a mouse, the trackpad's for
/// anything else). A history swipe is decided over several events and the
/// page's and history's replies that come between them, when the current
/// event is no longer the gesture's: asked there, a Magic Mouse got the
/// Trackpad's switch, and with that one off or set to three fingers its
/// swipes never went back (alpha chat 2026-11-19, 0.50.2). So the swipe
/// keeps the device its own wheels came from and asks for that device's
/// switch, whenever it asks.
struct SwipeBetweenPages: Equatable {
    enum Device: Equatable {
        /// A built-in or Magic Trackpad.
        case trackpad
        /// A Magic Mouse, or another mouse that scrolls in gestures.
        case mouse
        /// No sender the window server knows (a made-up event): AppKit
        /// gives it the trackpad's switch, and so does this.
        case unknown
    }

    /// System Settings › Trackpad › Swipe between pages, "Scroll left or
    /// right with two fingers". Off, or "Swipe with three fingers" (three
    /// fingers come as a swipe event, `step`, not as scrolls), is false.
    var trackpad: Bool
    /// System Settings › Mouse › Swipe between pages, "Scroll left or right
    /// with one finger".
    var mouse: Bool

    static let trackpadKey = "AppleEnableSwipeNavigateWithScrolls"
    static let mouseKey = "AppleEnableMouseSwipeNavigateWithScrolls"

    /// Read as AppKit reads them: an unset trackpad switch is on, an unset
    /// mouse switch is off.
    init(defaults: UserDefaults) {
        trackpad = defaults.object(forKey: Self.trackpadKey) == nil ? true : defaults.bool(forKey: Self.trackpadKey)
        mouse = defaults.object(forKey: Self.mouseKey) == nil ? false : defaults.bool(forKey: Self.mouseKey)
    }

    init(trackpad: Bool, mouse: Bool) {
        self.trackpad = trackpad
        self.mouse = mouse
    }

    static var current: SwipeBetweenPages { SwipeBetweenPages(defaults: .standard) }

    func allows(_ device: Device) -> Bool {
        device == .mouse ? mouse : trackpad
    }

    // MARK: - which device sent a scroll

    /// kCGScrollWheelEventSenderID-like field AppKit reads: the window
    /// server's id of the device that sent the event.
    private static let senderField = CGEventField(rawValue: 87)!

    /// The device behind a scroll event, as AppKit sorts it.
    @MainActor static func device(of event: NSEvent) -> Device {
        guard let sender = event.cgEvent?.getIntegerValueField(senderField), sender != 0 else { return .unknown }
        let id = UInt64(bitPattern: sender)
        if let known = senders[id] { return known }
        let sorted: Device = devices().map { Self.device(sender: id, in: $0) } ?? Device.unknown
        senders[id] = sorted
        return sorted
    }

    /// AppKit's `_NSScrollDeviceTypeForEvent`: a gesture-scrolling sender
    /// that is a trackpad is a trackpad; one that is a mouse and no
    /// trackpad (a Magic Trackpad is listed among the mice too) is a mouse.
    static func device(sender: UInt64, in devices: [String: Any]) -> Device {
        func listed(_ key: String) -> Bool {
            (devices[key] as? [Any])?.contains { ($0 as? NSNumber)?.uint64Value == sender } ?? false
        }
        guard listed("SLGestureScrollDeviceIDs") else { return .unknown }
        if listed("SLGestureScrollTrackpadDeviceIDs") || listed("SLTrackpadDeviceIDs") { return .trackpad }
        if listed("SLMouseDeviceIDs") { return .mouse }
        return .unknown
    }

    /// Senders already sorted. A device connected later has a new id and is
    /// looked up then.
    @MainActor private static var senders: [UInt64: Device] = [:]

    private static func devices() -> [String: Any]? {
        typealias Copy = @convention(c) () -> Unmanaged<CFDictionary>?
        guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(skyLight, "SLSCopyDevicesDictionary") else { return nil }
        return unsafeBitCast(symbol, to: Copy.self)()?.takeRetainedValue() as? [String: Any]
    }
}
