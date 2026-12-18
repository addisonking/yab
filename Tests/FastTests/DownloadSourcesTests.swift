import Testing
@testable import Fast

/// A closed tab's native browser stays while its download can still be
/// reported (row 3330, row 2977): CEF stops a download's updates once the
/// browser that started it is gone.
@Suite
struct DownloadSourcesTests {
    @Test func aTabWithoutFilesClosesAtOnce() {
        var sources = DownloadSources()
        let r1 = sources.closing("a", live: ["b"])
        #expect(!r1)
        #expect(sources.held.isEmpty)
    }

    @Test func aClosedSourceStaysUntilItsLastFileEnds() {
        var sources = DownloadSources()
        let r2 = sources.closing("a", live: ["a", "a", "b"])
        #expect(r2)
        let r3 = sources.release("a", live: ["a"])
        #expect(!r3)
        let r4 = sources.release("a", live: ["b"])
        #expect(r4)
        #expect(sources.held.isEmpty)
        // Said once: a later end of another tab's file changes nothing.
        let r5 = sources.release("a", live: [])
        #expect(!r5)
    }

    @Test func aResumableInterruptionKeepsItsSourceUntilLetGo() {
        var sources = DownloadSources()
        sources.rest("d1", tab: "a")
        let r6 = sources.closing("a", live: [])
        #expect(r6)
        let r7 = sources.release("a", live: [])
        #expect(!r7)
        sources.letGo("d1")
        let r8 = sources.release("a", live: [])
        #expect(r8)
    }

    @Test func tryAgainMovesTheFileBackUnderWay() {
        var sources = DownloadSources()
        sources.rest("d1", tab: "a")
        let r9 = sources.closing("a", live: [])
        #expect(r9)
        sources.resumed("d1")
        // Under way again: the live download holds it now.
        let r10 = sources.release("a", live: ["a"])
        #expect(!r10)
        let r11 = sources.release("a", live: [])
        #expect(r11)
    }

    @Test func anOpenTabIsNeverHeld() {
        var sources = DownloadSources()
        sources.rest("d1", tab: "a")
        let r12 = sources.release("a", live: [])
        #expect(!r12)
        #expect(sources.held.isEmpty)
    }
}
