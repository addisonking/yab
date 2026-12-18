import AppKit
import Testing
import YabCoreClient
@testable import Fast

@Suite(.serialized)
@MainActor
struct ChromiumNativeMediaSessionTests {
    private func snapshot() -> [String: JSONValue] {
        ["version": .number(1), "available": .bool(true), "profile": .string("fixture-profile"),
         "browserId": .number(7), "token": .string("native-session-token"), "document": .string("native-document"),
         "frameId": .string("native-frame"), "session": .string("native-session"), "playback": .string("playing"),
         "hideMetadata": .bool(false), "title": .string("Native track"), "artist": .string("Artist"),
         "actions": .array(["play", "pause", "seek", "next", "toggleMicrophone", "toggleCamera", "hangUp"].map(JSONValue.string)),
         "position": .object(["position": .number(9), "duration": .number(120), "rate": .number(1)]),
         "reportedMicrophone": .string("muted"), "reportedCamera": .string("on"), "reportedPiP": .bool(true)]
    }

    @Test func nativeActionsCarryExactOwnerAndToken() throws {
        let value = try #require(ChromiumNativeMediaSession(snapshot(), profile: "fixture-profile"))
        #expect(value.parameters(action: "toggle") == ["profile": .string("fixture-profile"), "token": .string("native-session-token"), "action": .string("pause")])
        #expect(value.parameters(action: "seekto", seconds: 42)?["seconds"] == .number(42))
        #expect(value.parameters(action: "toggleMicrophone")?["action"] == .string("toggleMicrophone"))
        #expect(value.parameters(action: "toggleCamera") != nil)
        #expect(value.parameters(action: "hangUp") != nil)
        #expect(value.parameters(action: "previous") == nil)
        #expect(value.parameters(action: "seekto", seconds: -.infinity) == nil)
        #expect(value.parameters(action: "seekto", seconds: 121) == nil)
        #expect(value.parameters(action: "pause", seconds: 1) == nil)
    }

    @Test func foreignIncompleteAndRetiredSnapshotsAreRefused() {
        #expect(ChromiumNativeMediaSession(snapshot(), profile: "foreign-profile") == nil)
        for key in ["token", "document", "frameId", "session", "browserId", "hideMetadata"] {
            var value = snapshot(); value.removeValue(forKey: key)
            #expect(ChromiumNativeMediaSession(value, profile: "fixture-profile") == nil)
        }
        var value = snapshot(); value["available"] = .bool(false)
        #expect(ChromiumNativeMediaSession(value, profile: "fixture-profile") == nil)
    }

    @Test func nativeMetadataPrivacyAndReportedCaptureStaySeparate() throws {
        var value = snapshot(); value["hideMetadata"] = .bool(true)
        let session = try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile"))
        #expect(session.title.isEmpty && session.artist.isEmpty && session.album.isEmpty)
        #expect(session.reportedMicrophone == "muted")
        #expect(session.reportedCamera == "on")
        #expect(session.reportedPiP)
        value["position"] = .object(["position": .number(121), "duration": .number(120)])
        #expect(ChromiumNativeMediaSession(value, profile: "fixture-profile")?.position == nil)
    }

    @Test func reportsCannotClaimCaptureAndRevocationDoesNotUseDOMFallback() {
        _ = NSApplication.shared
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab, profile: "fixture-profile")
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        var renderer = ChromiumMediaReport()
        renderer.session = .init(title: "Old renderer metadata", artist: "", album: "")
        page.receiveNativeAudible(renderer)
        page.receiveNativeMediaSession(snapshot())
        #expect(page.media.nativeSession?.token == "native-session-token")
        #expect(page.captureStatus == PageCaptureStatus(camera: .none, microphone: .none, screen: .none))
        #expect(page.sleepActivityUnavailable)
        #expect(page.media.report.session?.title == "Native track")
        #expect(page.remoteID == nil)
        var revoked = snapshot(); revoked["available"] = .bool(false)
        page.receiveNativeMediaSession(revoked)
        #expect(page.media.nativeSession == nil)
        #expect(page.media.report.session == nil)
        #expect(page.media.report.hideMetadata)
        #expect(page.media.rawReport.session?.title == "Old renderer metadata")
        #expect(page.routeNativeMediaAction("play"))
        #expect(page.remoteID == nil)
    }

    @Test func nativeArtworkUsesLargestDeclaredSize() throws {
        var value = snapshot()
        value["artwork"] = .array([96, 1280, 512].map { side in
            .object(["src": .string("https://fixture.test/\(side).png"),
                     "sizes": .array([.object(["width": .number(Double(side)), "height": .number(Double(side))])])])
        })
        let session = try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile"))
        #expect(session.artwork.first?.lastPathComponent == "1280.png")
    }

    /// Row 3105: a google.com search's muted previews and a page's idle
    /// MediaSession showed Paused and Play, and took macOS Now Playing.
    @Test func onlyAHeardDocumentHasSomethingToPlay() {
        _ = NSApplication.shared
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab, profile: "fixture-profile")
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        var muted = ChromiumMediaReport()
        muted.playing = true
        muted.media = .init(time: 2, duration: 10, paused: false, muted: true, video: true)
        page.receiveNativeAudible(muted)
        #expect(!page.media.report.heard)
        var idle = snapshot(); idle["playback"] = .string("paused")
        page.receiveNativeMediaSession(idle)
        #expect(page.media.report.session != nil && !page.media.report.heard)
        var loud = muted; loud.audible = true; loud.media?.muted = false
        page.receiveNativeAudible(loud)
        #expect(page.media.report.heard)
        // Paused afterwards: still something to play again.
        var paused = loud; paused.audible = false; paused.playing = false; paused.media?.paused = true
        page.receiveNativeAudible(paused)
        #expect(page.media.report.heard)
        // Another document of the tab starts unheard.
        var next = snapshot(); next["document"] = .string("next-document"); next["playback"] = .string("paused")
        page.receiveNativeMediaSession(next)
        #expect(!page.media.report.heard)
        // So does one with no media and no session left.
        page.receiveNativeAudible(loud)
        #expect(page.media.report.heard)
        var revoked = snapshot(); revoked["available"] = .bool(false)
        page.receiveNativeMediaSession(revoked)
        page.receiveNativeAudible(ChromiumMediaReport())
        #expect(!page.media.report.heard)
    }

    @Test func nativeArtworkIsBoundedAndNeverFallsBackAcrossPrivacy() throws {
        var value = snapshot()
        let unsafe = ["file:///private/secret.png", "https://user:password@fixture.test/art.png"]
        let safe = (0..<12).map { "https://fixture.test/art-\($0).png" }
        value["artwork"] = .array((unsafe + safe).map { .object(["src": .string($0)]) })
        let session = try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile"))
        #expect(session.artwork.map(\.absoluteString) == Array(safe.prefix(6)))
        value["hideMetadata"] = .bool(true)
        #expect(try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile")).artwork.isEmpty)
        value["hideMetadata"] = .bool(false)
        value["artwork"] = .array([.object(["src": .string("data:image/png;base64," + String(repeating: "A", count: 8192))])])
        #expect(try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile")).artwork.isEmpty)
    }

    @Test func nativeOSCommandsRequireOriginalSupportedActionsAndValidSeek() throws {
        var value = snapshot()
        value["actions"] = .array([.string("pause"), .string("seek")])
        #expect(try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile")).remoteCommands == ["pause", "toggle", "seekto"])
        value["playback"] = .string("paused")
        value.removeValue(forKey: "position")
        #expect(try #require(ChromiumNativeMediaSession(value, profile: "fixture-profile")).remoteCommands == ["pause"])
    }

    @Test func webKitPlaybackCannotBeStolenByAnUnchangedOrPausedCEFSession() {
        var ownership = ChromiumPlaybackOwnership<Int>()
        let initialPlay = ownership.receive(1, playing: true, metadataAllowed: true)
        #expect(initialPlay)
        ownership.cede() // Original WebKit native playback starts.
        let unchanged = ownership.receive(1, playing: true, metadataAllowed: true)
        #expect(!unchanged)
        let anotherPaused = ownership.receive(2, playing: false, metadataAllowed: true)
        #expect(!anotherPaused)
        let sourcePaused = ownership.receive(1, playing: false, metadataAllowed: true)
        #expect(!sourcePaused)
        let newPlay = ownership.receive(1, playing: true, metadataAllowed: true)
        #expect(newPlay)
        let privateMetadata = ownership.receive(1, playing: true, metadataAllowed: false)
        #expect(!privateMetadata)
        let metadataOnly = ownership.receive(1, playing: true, metadataAllowed: true)
        #expect(!metadataOnly)
        let newSession = ownership.receive(1, playing: true, metadataAllowed: true, sessionChanged: true)
        #expect(newSession)
        ownership.end(1)
        let afterEnd = ownership.receive(1, playing: true, metadataAllowed: true)
        #expect(afterEnd)
    }

    // MARK: several sources

    @Test func anotherPlayingSourceInheritsNowPlayingWhenTheOwnerEnds() {
        var ownership = ChromiumPlaybackOwnership<Int>()
        _ = ownership.receive(1, playing: true, metadataAllowed: true)
        _ = ownership.receive(2, playing: true, metadataAllowed: true)
        _ = ownership.receive(3, playing: true, metadataAllowed: true)
        #expect(ownership.owner == 3)
        // The sources that started earlier go on playing and cannot reclaim it.
        let reclaimed = ownership.receive(2, playing: true, metadataAllowed: true)
        #expect(!reclaimed)
        let inherited2 = ownership.end(3)
        #expect(inherited2 == 2)
        ownership.take(2)
        #expect(ownership.owner == 2)
        let resumed2 = ownership.receive(2, playing: true, metadataAllowed: true)
        #expect(resumed2)
        let inherited1 = ownership.end(2)
        #expect(inherited1 == 1)
    }

    @Test func aPausedOrHiddenSourceNeverInherits() {
        var ownership = ChromiumPlaybackOwnership<Int>()
        _ = ownership.receive(1, playing: true, metadataAllowed: true)
        _ = ownership.receive(2, playing: true, metadataAllowed: true)
        _ = ownership.receive(2, playing: false, metadataAllowed: true)
        _ = ownership.receive(3, playing: true, metadataAllowed: false)
        _ = ownership.receive(4, playing: true, metadataAllowed: true)
        #expect(ownership.owner == 4)
        // 2 paused and 3 is private: only 1 is left to inherit.
        let inherited = ownership.end(4)
        #expect(inherited == 1)
    }

    @Test func endingAnotherSourceOrOneWebKitReplacedNamesNoInheritor() {
        var ownership = ChromiumPlaybackOwnership<Int>()
        _ = ownership.receive(1, playing: true, metadataAllowed: true)
        _ = ownership.receive(2, playing: true, metadataAllowed: true)
        let ended1 = ownership.end(1)
        #expect(ended1 == nil)
        #expect(ownership.owner == 2)
        ownership.cede() // Original WebKit native playback starts.
        let ended2 = ownership.end(2)
        #expect(ended2 == nil)
        #expect(ownership.owner == nil)
    }

    // MARK: next and previous

    @Test func theBandOffersOnlyWhatTheNativeSessionRegistered() throws {
        // The fixture registers next and no previous.
        let session = try #require(ChromiumNativeMediaSession(snapshot(), profile: "fixture-profile"))
        var tune = Tune(title: "T", duration: 120, next: false, previous: true)
        let followedFixture = tune.follow(native: session, known: true)
        #expect(followedFixture)
        #expect(tune.next && !tune.previous)
        let followedSame = tune.follow(native: session, known: true)
        #expect(!followedSame)
        // Both registered: the island shows previous and next, not 15 seconds.
        var both = snapshot()
        both["actions"] = .array(["play", "pause", "next", "previous"].map(JSONValue.string))
        let album = try #require(ChromiumNativeMediaSession(both, profile: "fixture-profile"))
        let followedAlbum = tune.follow(native: album, known: true)
        #expect(followedAlbum)
        #expect(tune.next && tune.previous && !tune.seeks)
        // A native boundary with no session left has nothing to press.
        let clearedNative = tune.follow(native: nil, known: true)
        #expect(clearedNative)
        #expect(!tune.next && !tune.previous && tune.seeks)
        // No native session on the page at all: the page's own buttons, as read, stand.
        var page = Tune(title: "T", duration: 120, next: true, previous: true)
        let keptPageButtons = page.follow(native: nil, known: false)
        #expect(!keptPageButtons)
        #expect(page.next && page.previous)
    }

    // MARK: the line's length and place

    private func media(_ time: Double, _ duration: Double) -> ChromiumMediaReport.Media {
        ChromiumMediaReport.Media(time: time, duration: duration, paused: false)
    }

    @Test func aNewTrackNeverKeepsTheLastTracksLength() {
        var tune = Tune(title: "Second", duration: 300, elapsed: 0, stamp: 1, playing: true)
        let resetDuration = tune.absorb(nil, freshTrack: true, lastTime: 120, now: 5)
        #expect(resetDuration)
        #expect(tune.duration == 0)
        // Nothing left to reset.
        let nothingLeft = tune.absorb(nil, freshTrack: true, lastTime: nil, now: 6)
        #expect(!nothingLeft)
    }

    @Test func aNewTrackTakesThePlaceAndLengthOfTheReportThatNamedIt() {
        var tune = Tune(title: "Second", duration: 300, elapsed: 0, stamp: 1, playing: true)
        // The same time as the report before it, as when a paused page changes track.
        let absorbed = tune.absorb(media(4, 180), freshTrack: true, lastTime: 4, now: 9)
        #expect(absorbed)
        #expect(tune.elapsed == 4 && tune.duration == 180 && tune.stamp == 9)
    }

    @Test func aReportAboutSomethingElseLeavesTheRunningClockAlone() {
        var tune = Tune(title: "T", duration: 180, elapsed: 4, stamp: 1, playing: true)
        let ignoredSameTime = tune.absorb(media(4, 180), freshTrack: false, lastTime: 4, now: 9)
        #expect(!ignoredSameTime)
        #expect(tune.stamp == 1)
        let absorbedSeek = tune.absorb(media(30, 180), freshTrack: false, lastTime: 4, now: 9)
        #expect(absorbedSeek)
        #expect(tune.elapsed == 30 && tune.stamp == 9)
    }

    @Test func aLiveStreamKeepsItsOwnClock() {
        var tune = Tune(title: "Radio", live: true, elapsed: 50, stamp: 1, playing: true)
        let ignoredLive = tune.absorb(media(7, 0), freshTrack: true, lastTime: nil, now: 9)
        #expect(!ignoredLive)
        #expect(tune.elapsed == 50)
    }

    @Test func aZeroLengthPositionStateDoesNotEraseTheRenderersClock() {
        _ = NSApplication.shared
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab, profile: "fixture-profile")
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        var renderer = ChromiumMediaReport()
        renderer.media = media(42, 200)
        var reset = snapshot()
        reset["position"] = .object(["position": .number(0), "duration": .number(0)])
        page.receiveNativeMediaSession(reset)
        page.receiveNativeAudible(renderer)
        #expect(page.media.report.media?.time == 42)
        #expect(page.media.report.media?.duration == 200)
        // A position state with a length still wins, as it always did.
        page.receiveNativeMediaSession(snapshot())
        page.receiveNativeAudible(renderer)
        #expect(page.media.report.media?.time == 9)
        #expect(page.media.report.media?.duration == 120)
    }
    
    @Test func anInitialDurationIsAppliedEvenWhenTimeHasNotMoved() {
        var tune = Tune(title: "T", duration: 0, elapsed: 0, stamp: 1, playing: true)
        let appliedDuration = tune.absorb(media(0, 215), freshTrack: false, lastTime: 0, now: 9)
        #expect(appliedDuration)
        #expect(tune.duration == 215 && tune.elapsed == 0)
        // Once the duration is known, another report at the same place does nothing.
        let repeatedReport = tune.absorb(media(0, 215), freshTrack: false, lastTime: 0, now: 12)
        #expect(!repeatedReport)
    }

    @Test func aPurgedSourceIsSkippedWhenChoosingTheNextOwner() {
        var ownership = ChromiumPlaybackOwnership<Int>()
        _ = ownership.receive(1, playing: true, metadataAllowed: true)
        _ = ownership.receive(2, playing: true, metadataAllowed: true)
        _ = ownership.receive(3, playing: true, metadataAllowed: true)
        #expect(ownership.owner == 3)
        // Source 2 goes away without owning the session (as a deallocated page purged in ended).
        let endedPurged = ownership.end(2)
        #expect(endedPurged == nil)
        let inheritedAfterPurge = ownership.end(3)
        #expect(inheritedAfterPurge == 1)
    }

    @Test func handoffAdvancesPlayingPositionAndClampsToDuration() {
        var report = ChromiumMediaReport()
        report.playing = true
        report.heard = true
        report.media = media(10, 120)
        var cached = ChromiumCachedMediaReport(report, at: 100)

        // A stale metadata/audible update with the same renderer time keeps the original timestamp.
        var stale = report
        stale.audible = true
        cached.update(stale, at: 112)
        #expect(cached.recordedAt == 100)

        let handedOff = cached.advanced(at: 120)
        #expect(handedOff.media?.time == 30)

        // Advancing past duration clamps to duration.
        let clamped = cached.advanced(at: 260)
        #expect(clamped.media?.time == 120)

        // Unknown duration advances without clamping.
        var live = report
        live.media = media(50, 0)
        let liveCached = ChromiumCachedMediaReport(live, at: 100)
        #expect(liveCached.advanced(at: 125).media?.time == 75)
    }

    @Test func cachedReportResetsTimestampOnPauseSeekOrTrackChangeAndSkipsPausedAdvance() {
        var report = ChromiumMediaReport()
        report.playing = true
        report.session = .init(title: "Track 1", artist: "Artist", album: "")
        report.media = media(10, 120)
        var cached = ChromiumCachedMediaReport(report, at: 100)

        // Pausing updates recordedAt and does not advance.
        var paused = report
        paused.playing = false
        paused.media = media(20, 120)
        cached.update(paused, at: 110)
        #expect(cached.recordedAt == 110)
        #expect(cached.advanced(at: 130).media?.time == 20)

        // Resuming starts a fresh timestamp from the paused position.
        var resumed = paused
        resumed.playing = true
        cached.update(resumed, at: 115)
        #expect(cached.recordedAt == 115)
        #expect(cached.advanced(at: 125).media?.time == 30)

        // Track change with the same time resets the timestamp.
        var nextTrack = resumed
        nextTrack.session = .init(title: "Track 2", artist: "Artist", album: "")
        cached.update(nextTrack, at: 140)
        #expect(cached.recordedAt == 140)
        #expect(cached.advanced(at: 145).media?.time == 25)

        // Unknown time stays -1.
        var unknownTime = nextTrack
        unknownTime.media = media(-1, 120)
        let unknownCached = ChromiumCachedMediaReport(unknownTime, at: 100)
        #expect(unknownCached.advanced(at: 150).media?.time == -1)
    }
}
