import ScreenCaptureKit
import Testing
@testable import Fast

// macOS's share picker for a Chromium page (ShareNative.swift). macOS walks
// its list of watchers on a queue of its own as it tells them what was
// picked; Yab taking itself off that list from the main thread meanwhile
// crashed the app inside ScreenCaptureKit ("Collection was mutated while
// being enumerated", crash reports 3129, 3586, 3974, 4542). The watcher is
// put on the list once and never taken off it.
struct ShareSystemPickerTests {
    final class Picker: ShareSystemPicking {
        var defaultConfiguration = SCContentSharingPickerConfiguration()
        var isActive = false
        var added = 0
        var removed = 0
        var presented = 0
        func add(_ observer: any SCContentSharingPickerObserver) { added += 1 }
        func remove(_ observer: any SCContentSharingPickerObserver) { removed += 1 }
        func present() { presented += 1 }
    }

    @MainActor @Test func watchesOnceAndNeverLetsGo() {
        let picker = Picker()
        let share = ShareSystemPicker(picker: picker)
        var answers = 0
        share.present(windows: true) { _ in answers += 1 }
        #expect(picker.isActive)
        share.settle(nil)
        #expect(!picker.isActive)
        share.present(windows: false) { _ in answers += 1 }
        share.settle(nil)
        #expect(answers == 2)
        #expect(picker.presented == 2)
        #expect(picker.added == 1)
        #expect(picker.removed == 0)
    }

    /// WebKit's own picker answers the same watchers: with nothing asked
    /// here, its answer neither reaches a page here nor puts its picker away.
    @MainActor @Test func leavesAnAnswerItDidNotAskFor() {
        let picker = Picker()
        let share = ShareSystemPicker(picker: picker)
        share.present(windows: true) { _ in }
        share.settle(nil)
        picker.isActive = true
        share.settle(nil)
        #expect(picker.isActive)
    }
}
