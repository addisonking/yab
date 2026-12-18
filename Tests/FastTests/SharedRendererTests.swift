import Testing
@testable import Fast

// A Chromium renderer is often shared by tabs of one site: Meet opened from
// Calendar lives in Calendar's. Ending a page that stopped answering ended
// that whole process, and the call in it (feedback 2867, 3073, 3185).
// StuckWatch.cuts names what ending it would cut, and ChromiumPage
// .killContent leaves such a process alone.
struct SharedRendererTests {
    @MainActor @Test func aSilentNeighbourMayGo() {
        #expect(StuckWatch.cuts([]) == nil)
        #expect(StuckWatch.cuts([Tab(), Tab()]) == nil)
    }

    @MainActor @Test func soundInTheSameProcessKeepsIt() {
        let playing = Tab()
        playing.noisy = true
        #expect(StuckWatch.cuts([Tab(), playing]) == "sound playing")
    }
}
