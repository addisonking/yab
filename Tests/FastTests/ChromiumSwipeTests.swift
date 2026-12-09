import AppKit
import Testing
import YabCoreClient
@testable import Fast

@MainActor
struct ChromiumSwipeTests {
    @Test func appKitPhasesBecomeCoreGraphicsFields() {
        #expect(ChromiumWheelPhase.gesture([]) == 0)
        #expect(ChromiumWheelPhase.gesture(.mayBegin) == 128)
        #expect(ChromiumWheelPhase.gesture(.began) == 1)
        #expect(ChromiumWheelPhase.gesture(.changed) == 2)
        #expect(ChromiumWheelPhase.gesture(.ended) == 4)
        #expect(ChromiumWheelPhase.gesture(.cancelled) == 8)
        #expect(ChromiumWheelPhase.momentum(.began) == 1)
        #expect(ChromiumWheelPhase.momentum(.changed) == 2)
        #expect(ChromiumWheelPhase.momentum(.ended) == 3)
    }

    @Test func nativeWheelRoundTripPreservesGestureAndMomentum() throws {
        for (gesture, momentum) in [(128, 0), (1, 0), (2, 0), (4, 0), (8, 0), (0, 1), (0, 2), (0, 3)] {
            let input = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 2, wheel1: 0, wheel2: 40, wheel3: 0))
            input.flags = []
            input.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(gesture))
            input.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
            let event = try #require(NSEvent(cgEvent: input))
            let output = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 2, wheel1: 0, wheel2: 40, wheel3: 0))
            output.flags = []
            output.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(ChromiumWheelPhase.gesture(event.phase)))
            output.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(ChromiumWheelPhase.momentum(event.momentumPhase)))
            let forwarded = try #require(NSEvent(cgEvent: output))
            #expect(forwarded.phase == event.phase)
            #expect(forwarded.momentumPhase == event.momentumPhase)
        }
    }
    /// Positive navigation fixtures do not depend on the worker's Trackpad setting.
    private func swipeFixture(_ page: ChromiumPage?,
        history: (@MainActor () async throws -> ChromiumHistorySnapshot)? = nil,
        wheel: (@MainActor (NSEvent) -> Void)? = nil,
        evaluate: (@MainActor (String) -> Void)? = nil) -> ChromiumSwipe {
        let swipe = ChromiumSwipe(page, history: history, wheel: wheel, evaluate: evaluate)
        swipe.swipeTrackingEnabled = { _ in true }
        return swipe
    }

    private func wheel(x: Int32 = 0, y: Int32 = 0, phase: Int64 = 2, momentum: Int64 = 0) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
            wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        cg.flags = []
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try #require(NSEvent(cgEvent: cg))
    }

    @Test func aDisabledSystemSwipeLeavesEveryWheelWithThePage() async throws {
        let empty = try ChromiumHistorySnapshot(.object(["entries": .array([]), "currentIndex": .number(-1)]))
        var forwarded: [NSEvent] = []
        var scripts: [String] = []
        var reads = 0
        let swipe = swipeFixture(nil, history: { reads += 1; return empty },
            wheel: { forwarded.append($0) }, evaluate: { scripts.append($0) })
        swipe.swipeTrackingEnabled = { _ in false }
        let events = [try wheel(phase: 1), try wheel(x: 400), try wheel(phase: 4),
                      try wheel(y: -20, phase: 0, momentum: 1),
                      try wheel(y: -15, phase: 0, momentum: 2),
                      try wheel(phase: 0, momentum: 3), try wheel(y: -10, phase: 0)]
        for event in events { swipe.receive(event) }
        for _ in 0..<10 { await Task.yield() }
        #expect(forwarded.count == events.count)
        for (received, original) in zip(forwarded, events) { #expect(received === original) }
        #expect(reads == 0)
        #expect(scripts.isEmpty)
        #expect(swipe.swipeSettled)
    }

    @Test func disablingDuringHistoryPreservesScrollingAndANewGestureCanStart() async throws {
        let empty = try ChromiumHistorySnapshot(.object(["entries": .array([]), "currentIndex": .number(-1)]))
        var enabled = true
        var reads = 0
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        defer { pending?.resume(returning: empty) }
        var forwarded: [NSEvent] = []
        let swipe = swipeFixture(nil, history: {
            reads += 1
            if reads == 1 { return await withCheckedContinuation { pending = $0 } }
            return empty
        }, wheel: { forwarded.append($0) }, evaluate: { _ in })
        swipe.swipeTrackingEnabled = { _ in enabled }
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let reply = try #require(pending)
        let epoch = swipe.swipeGesture
        enabled = false
        let tail = try wheel(x: 300)
        swipe.receive(tail)
        #expect(forwarded.last === tail)
        #expect(swipe.swipeGesture != epoch && swipe.swipeSettled)
        pending = nil
        reply.resume(returning: empty)
        for _ in 0..<10 { await Task.yield() }
        #expect(swipe.swipeSettled)
        enabled = true
        swipe.receive(try wheel(x: 400))
        #expect(reads == 1, "A tail is not a new gesture when tracking is enabled again")
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        for _ in 0..<100 where reads < 2 { await Task.yield() }
        #expect(reads == 2)
        swipe.invalidate()
    }

    @Test func disablingBeforeTheFinalPageReplyCannotNavigate() async throws {
        let empty = try ChromiumHistorySnapshot(.object(["entries": .array([]), "currentIndex": .number(-1)]))
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        var returned = false
        tab.onFrom = { _ in returned = true }
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        defer { pending?.resume(returning: empty) }
        let swipe = swipeFixture(page, history: {
            await withCheckedContinuation { pending = $0 }
        }, wheel: { _ in }, evaluate: { _ in })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let reply = try #require(pending)
        swipe.answer(free: true, gesture: swipe.swipeGesture)
        swipe.receive(try wheel(x: 400))
        swipe.receive(try wheel(phase: 4))
        let epoch = swipe.swipeGesture
        swipe.swipeTrackingEnabled = { _ in false }
        swipe.answer(free: true, gesture: epoch, finished: true)
        #expect(!returned)
        #expect(tab.pull == nil && swipe.swipeSettled)
        pending = nil
        reply.resume(returning: empty)
        for _ in 0..<10 { await Task.yield() }
        #expect(!returned && tab.pull == nil)
        swipe.invalidate()
    }

    @Test func aLateHistoryReplyCannotShowThePillAfterDisabling() async throws {
        let empty = try ChromiumHistorySnapshot(.object(["entries": .array([]), "currentIndex": .number(-1)]))
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        defer { pending?.resume(returning: empty) }
        let swipe = swipeFixture(page, history: {
            await withCheckedContinuation { pending = $0 }
        }, wheel: { _ in }, evaluate: { _ in })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let reply = try #require(pending)
        swipe.answer(free: true, gesture: swipe.swipeGesture)
        try #require(tab.pull != nil)
        swipe.swipeTrackingEnabled = { _ in false }
        pending = nil
        reply.resume(returning: empty)
        for _ in 0..<100 where !swipe.swipeSettled { await Task.yield() }
        #expect(swipe.swipeSettled && tab.pull == nil)
        swipe.invalidate()
    }

    @Test func stalledHistoryDoesNotHoldAnyWheel() async throws {
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        var forwarded: [NSEvent] = []
        var reads = 0
        let swipe = swipeFixture(nil, history: {
            reads += 1
            return await withCheckedContinuation { pending = $0 }
        }, wheel: { forwarded.append($0) })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20, y: -5))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        #expect(reads == 1)
        let reply = try #require(pending)
        swipe.receive(try wheel(y: -40))
        swipe.receive(try wheel(phase: 4))
        swipe.receive(try wheel(y: -20, phase: 0, momentum: 1))
        swipe.receive(try wheel(phase: 0, momentum: 3))
        #expect(forwarded.count == 6, "History must not delay changed, ended or momentum events")
        // A second gesture also goes through before the old history replies.
        swipe.receive(try wheel(phase: 1))
        #expect(forwarded.count == 7)
        let gesture = swipe.swipeGesture
        reply.resume(returning: try ChromiumHistorySnapshot(.object([
            "entries": .array([]), "currentIndex": .number(-1)])))
        for _ in 0..<10 { await Task.yield() }
        #expect(swipe.swipeGesture == gesture)
        #expect(!swipe.swipeSettled, "The old history must not spend the new gesture")
        swipe.receive(try wheel(y: -50))
        #expect(forwarded.count == 8)
        swipe.invalidate()
    }

    @Test(arguments: [false, true])
    func invalidationClosesTheForwardedGestureOnce(momentum: Bool) throws {
        var forwarded: [NSEvent] = []
        let swipe = swipeFixture(nil, wheel: { forwarded.append($0) })
        swipe.receive(try wheel(y: -30, phase: momentum ? 0 : 1, momentum: momentum ? 1 : 0))
        swipe.invalidate()
        #expect(forwarded.count == 2)
        let terminal = try #require(forwarded.last)
        #expect(terminal.scrollingDeltaX == 0)
        #expect(terminal.scrollingDeltaY == 0)
        #expect(terminal.phase == (momentum ? [] : .cancelled))
        #expect(terminal.momentumPhase == (momentum ? .ended : []))
        swipe.invalidate()
        #expect(forwarded.count == 2)
        swipe.receive(try wheel(y: -20))
        swipe.receive(try wheel(phase: 4))
        swipe.receive(try wheel(y: -15, phase: 0, momentum: 1))
        #expect(forwarded.count == 2, "The interrupted tail must not relatch the old target")
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(y: -40))
        #expect(forwarded.count == 4, "A new vertical gesture must work without reload")
        swipe.invalidate()
    }

    @Test func releaseBeforeHistoryReplyStillReturnsToSource() async throws {
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        var returned = false
        tab.onFrom = { _ in returned = true }
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        let swipe = swipeFixture(page, history: {
            await withCheckedContinuation { pending = $0 }
        }, wheel: { _ in }, evaluate: { _ in })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let reply = try #require(pending)
        swipe.answer(free: true, gesture: swipe.swipeGesture)
        swipe.receive(try wheel(x: 400))
        swipe.receive(try wheel(phase: 4))
        swipe.answer(free: true, gesture: swipe.swipeGesture, finished: true)
        #expect(returned, "A history read must not gate the first native/source destination")
        reply.resume(returning: try ChromiumHistorySnapshot(.object([
            "entries": .array([]), "currentIndex": .number(-1)])))
        await Task.yield()
        swipe.invalidate()
    }

    @Test func firstPageSwipeUsesTheSharedBackAtStartCallback() throws {
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        tab.backSourceAvailable = true
        var returned = false
        tab.onBackAtStart = { _ in returned = true; return true }
        tab.onFrom = { _ in Issue.record("The shared Back callback already handled the source") }
        let list = PageNavigationList.immediate(page: page, tab: tab, back: true)
        list.take(try #require(list.stops.first))
        #expect(returned)
    }

    @Test func sourceDestinationDoesNotNeedAHistoryReply() async throws {
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        var returned = false
        tab.onFrom = { _ in returned = true }
        let list = PageNavigationList.immediate(page: page, tab: tab, back: true)
        #expect(list.stops.map(\.kind) == [.from])
        list.take(try #require(list.stops.first))
        #expect(returned)
        #expect(page.remoteID == nil)
        #expect(PageNavigationList.immediate(page: page, tab: tab, back: false).stops.isEmpty)
    }

    @Test func completedGestureNeedsNoExtraTerminalEvent() throws {
        var forwarded: [NSEvent] = []
        let swipe = swipeFixture(nil, wheel: { forwarded.append($0) })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(phase: 4))
        swipe.invalidate()
        #expect(forwarded.count == 2)
    }

    @Test func verticalGestureDoesNotReadHistory() throws {
        var reads = 0
        var count = 0
        let swipe = swipeFixture(nil, history: {
            reads += 1
            throw CancellationError()
        }, wheel: { _ in count += 1 })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 1, y: -40))
        swipe.receive(try wheel(phase: 4))
        #expect(count == 3)
        #expect(reads == 0)
    }

    @Test func verticalAndMomentumWheelsHaveNoScriptBarrier() throws {
        var order: [String] = []
        let swipe = swipeFixture(nil, wheel: { _ in order.append("wheel") },
            evaluate: { _ in order.append("script") })
        for event in [try wheel(phase: 128), try wheel(phase: 1),
                      try wheel(x: 1, y: -40), try wheel(x: 2, y: -30),
                      try wheel(phase: 4), try wheel(y: -20, phase: 0, momentum: 1),
                      try wheel(y: -10, phase: 0, momentum: 2),
                      try wheel(phase: 0, momentum: 3)] {
            swipe.receive(event)
        }
        #expect(order == Array(repeating: "wheel", count: 8))
    }

    @Test(arguments: [false, true])
    func sidewaysOwnershipStartsBeforeItsFirstWheel(beganWithDelta: Bool) throws {
        var order: [String] = []
        let swipe = swipeFixture(nil, wheel: { _ in order.append("wheel") },
            evaluate: { source in
                if source.contains(".begin(") { order.append("begin") }
            })
        swipe.receive(try wheel(x: beganWithDelta ? 20 : 0, phase: 1))
        swipe.receive(try wheel(x: 20))
        swipe.receive(try wheel(x: 25))
        #expect(order == (beganWithDelta
            ? ["begin", "wheel", "wheel", "wheel"]
            : ["wheel", "begin", "wheel", "wheel"]))
        swipe.invalidate()
    }

    @Test func aNewVerticalGestureDoesNotRestartSidewaysObservation() throws {
        var scripts = 0
        let swipe = swipeFixture(nil, wheel: { _ in }, evaluate: { _ in scripts += 1 })
        swipe.receive(try wheel(x: 20, phase: 1))
        swipe.receive(try wheel(phase: 4))
        let before = scripts
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(y: -40))
        swipe.receive(try wheel(x: 10, y: -1))
        swipe.receive(try wheel(phase: 4))
        #expect(scripts == before)
        swipe.invalidate()
    }

    @Test func historyDeadlineCannotHoldOrLaterArmTheGesture() async throws {
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        var count = 0
        let swipe = swipeFixture(nil, history: {
            await withCheckedContinuation { pending = $0 }
        }, wheel: { _ in count += 1 })
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20, y: -5))
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let reply = try #require(pending)
        try await Task.sleep(nanoseconds: 850_000_000)
        #expect(swipe.swipeSettled)
        swipe.receive(try wheel(y: -40))
        swipe.receive(try wheel(phase: 4))
        #expect(count == 4)
        reply.resume(returning: try ChromiumHistorySnapshot(.object([
            "entries": .array([]), "currentIndex": .number(-1)])))
        for _ in 0..<10 { await Task.yield() }
        #expect(swipe.swipeSettled)
        swipe.invalidate()
    }

    // MARK: - Swipe between pages, per device

    /// One back swipe sent by `device` under `setting`, its history still
    /// on the way, the page's replies arriving between wheels as they do.
    /// Whether it went back, and which devices' switches were asked.
    private func swipeBack(from device: SwipeBetweenPages.Device, under setting: SwipeBetweenPages) async throws
        -> (went: Bool, forwarded: Int, asked: [SwipeBetweenPages.Device], settled: Bool) {
        let tab = Tab(shy: true, engine: .chromium)
        defer { tab.close() }
        let page = ChromiumPage(tab: tab)
        tab.fromTitle = { _ in "Source" }
        var returned = false
        tab.onFrom = { _ in returned = true }
        var pending: CheckedContinuation<ChromiumHistorySnapshot, Never>?
        var forwarded = 0
        let swipe = swipeFixture(page, history: {
            await withCheckedContinuation { pending = $0 }
        }, wheel: { _ in forwarded += 1 }, evaluate: { _ in })
        var asked: [SwipeBetweenPages.Device] = []
        swipe.swipeTrackingEnabled = { asked.append($0); return setting.allows($0) }
        let wheels = { swipe.swipeDevice = { _ in device } }
        // Replies come with whatever event the app last had, none of the
        // gesture's: they must not need one to know the device.
        let replies = { swipe.swipeDevice = { _ in Issue.record("Only wheels name the device"); return .unknown } }
        wheels()
        swipe.receive(try wheel(phase: 1))
        swipe.receive(try wheel(x: 20))
        if setting.allows(device) {
            for _ in 0..<100 where pending == nil { await Task.yield() }
            _ = try #require(pending)
        }
        replies()
        swipe.answer(free: true, gesture: swipe.swipeGesture)
        wheels()
        swipe.receive(try wheel(x: 400))
        swipe.receive(try wheel(phase: 4))
        replies()
        swipe.answer(free: true, gesture: swipe.swipeGesture, finished: true)
        let result = (returned, forwarded, asked, tab.pull == nil && swipe.swipeSettled)
        pending?.resume(returning: try ChromiumHistorySnapshot(.object(["entries": .array([]), "currentIndex": .number(-1)])))
        for _ in 0..<10 { await Task.yield() }
        swipe.invalidate()
        return result
    }

    /// Every device and switch: trackpad on (two fingers) or off (off, or
    /// three fingers), mouse on (one finger) or off. Only the switch of the
    /// device that sent the gesture counts, also for the page's last reply,
    /// which arrives with no wheel of the gesture current (alpha chat
    /// 2026-11-19: a Magic Mouse, Trackpad's switch off, never went back).
    @Test(arguments: [SwipeBetweenPages.Device.mouse, .trackpad, .unknown], [false, true])
    func eachDeviceFollowsItsOwnSwitch(device: SwipeBetweenPages.Device, trackpad: Bool) async throws {
        for mouse in [false, true] {
            let setting = SwipeBetweenPages(trackpad: trackpad, mouse: mouse)
            let swipe = try await swipeBack(from: device, under: setting)
            let allowed = device == .mouse ? mouse : trackpad
            #expect(swipe.went == allowed, "\(device), trackpad \(trackpad), mouse \(mouse)")
            #expect(swipe.forwarded == 4, "The page scrolls as always, whatever the switch")
            #expect(swipe.asked.allSatisfy { $0 == device }, "asked for \(swipe.asked)")
            if !allowed { #expect(swipe.settled) }
        }
    }

    /// The reporter's Mac: Magic Mouse's switch on, the Trackpad's off or
    /// three fingers. A Magic Mouse swipe goes back; a trackpad swipe on
    /// the same Mac still does not (register 536, feedback 2688).
    @Test func magicMouseGoesBackWhileTheTrackpadStaysOff() async throws {
        let reporter = SwipeBetweenPages(trackpad: false, mouse: true)
        let mouse = try await swipeBack(from: .mouse, under: reporter)
        let trackpad = try await swipeBack(from: .trackpad, under: reporter)
        #expect(mouse.went)
        #expect(!trackpad.went && trackpad.settled)
    }

    /// Read as AppKit reads them: an unset trackpad switch is on, an unset
    /// mouse switch is off.
    @Test func switchesAreReadAsAppKitReadsThem() throws {
        let name = "yab.swipe-between-pages.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SwipeBetweenPages(defaults: defaults) == SwipeBetweenPages(trackpad: true, mouse: false))
        for trackpad in [false, true] {
            for mouse in [false, true] {
                defaults.set(trackpad, forKey: SwipeBetweenPages.trackpadKey)
                defaults.set(mouse, forKey: SwipeBetweenPages.mouseKey)
                let read = SwipeBetweenPages(defaults: defaults)
                #expect(read == SwipeBetweenPages(trackpad: trackpad, mouse: mouse))
                #expect(read.allows(.trackpad) == trackpad)
                #expect(read.allows(.unknown) == trackpad)
                #expect(read.allows(.mouse) == mouse)
            }
        }
    }

    /// The window server's lists, shaped as m4's Magic Trackpad reported
    /// them (farm 2454fc55), with a Magic Mouse and a clicking mouse added.
    @Test func sendersAreSortedAsAppKitSortsThem() {
        let trackpad: UInt64 = 4299205068, magicMouse: UInt64 = 4299205100, wheelMouse: UInt64 = 4299205200
        let devices: [String: Any] = [
            "SLGestureScrollDeviceIDs": [NSNumber(value: trackpad), NSNumber(value: magicMouse)],
            "SLGestureScrollTrackpadDeviceIDs": [NSNumber(value: trackpad)],
            "SLTrackpadDeviceIDs": [NSNumber(value: trackpad)],
            "SLMouseDeviceIDs": [NSNumber(value: trackpad), NSNumber(value: magicMouse), NSNumber(value: wheelMouse)],
        ]
        #expect(SwipeBetweenPages.device(sender: trackpad, in: devices) == .trackpad)
        #expect(SwipeBetweenPages.device(sender: magicMouse, in: devices) == .mouse)
        #expect(SwipeBetweenPages.device(sender: wheelMouse, in: devices) == .unknown)
        #expect(SwipeBetweenPages.device(sender: 1, in: devices) == .unknown)
        #expect(SwipeBetweenPages.device(sender: magicMouse, in: [:]) == .unknown)
    }

    @MainActor @Test func aMadeUpWheelHasNoSender() throws {
        #expect(SwipeBetweenPages.device(of: try wheel(x: 20)) == .unknown)
    }
}
