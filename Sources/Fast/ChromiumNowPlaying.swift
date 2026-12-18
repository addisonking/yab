import AppKit
import MediaPlayer

/// A metadata refresh cannot reclaim playback after another engine starts.
/// Only a new playback transition can take ownership again.
struct ChromiumPlaybackOwnership<Key: Hashable> {
    private(set) var owner: Key?
    private var playback: [Key: Bool] = [:]
    private var allowed: [Key: Bool] = [:]
    /// What plays now, the one that started last first: who inherits the
    /// session when its owner is gone.
    private var playing: [Key] = []
    mutating func receive(_ key: Key, playing isPlaying: Bool, metadataAllowed: Bool, sessionChanged: Bool = false) -> Bool {
        let started = isPlaying && (playback[key] != true || sessionChanged)
        playback[key] = isPlaying
        allowed[key] = metadataAllowed
        if started { playing.removeAll { $0 == key }; playing.insert(key, at: 0) }
        else if !isPlaying { playing.removeAll { $0 == key } }
        guard metadataAllowed else {
            if owner == key { owner = nil }
            return false
        }
        if owner != key, started { owner = key }
        return owner == key
    }
    mutating func cede() { owner = nil }
    /// `key` is gone. When it owned the session, the one that still plays
    /// and may show its metadata, the one that started last, is returned to
    /// take it over: without that, another tab's sound went on with a blank
    /// Now Playing, since a metadata refresh never reclaims it. Nil when
    /// `key` did not own it, or when WebKit has it (`cede`).
    @discardableResult
    mutating func end(_ key: Key) -> Key? {
        playback.removeValue(forKey: key)
        allowed.removeValue(forKey: key)
        playing.removeAll { $0 == key }
        guard owner == key else { return nil }
        owner = nil
        return playing.first { allowed[$0] == true }
    }
    /// The inheritor `end` named takes the session.
    mutating func take(_ key: Key) { owner = key }
}

/// MediaPlayer may invoke handlers off the main actor. Only immutable
/// command admission crosses that callback; native dispatch stays on main.
private final class ChromiumNowPlayingAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: Set<String> = []
    private var epoch = UUID()
    func update(_ actions: Set<String>, epoch: UUID) {
        lock.lock(); defer { lock.unlock() }
        self.actions = actions; self.epoch = epoch
    }
    func accepted(_ action: String) -> UUID? {
        lock.lock(); defer { lock.unlock() }
        return actions.contains(action) ? epoch : nil
    }
}

/// Cached report for a page with the timestamp when its playback position was
/// recorded, so handing Now Playing back to a page that kept playing does not
/// rewind Control Center to an earlier play, pause, or seek position.
struct ChromiumCachedMediaReport {
    var report: ChromiumMediaReport
    var recordedAt: CFTimeInterval

    init(_ report: ChromiumMediaReport, at now: CFTimeInterval) {
        self.report = report
        self.recordedAt = now
    }

    mutating func update(_ incoming: ChromiumMediaReport, at now: CFTimeInterval) {
        let sameTrack = incoming.session?.title == report.session?.title
            && incoming.session?.artist == report.session?.artist
            && incoming.session?.album == report.session?.album
            && incoming.media?.duration == report.media?.duration
        let sameStaleTime = report.playing && incoming.playing
            && sameTrack
            && incoming.media?.time == report.media?.time
            && (incoming.media?.time ?? -1) >= 0
        report = incoming
        if !sameStaleTime {
            recordedAt = now
        }
    }

    func advanced(at now: CFTimeInterval) -> ChromiumMediaReport {
        var copy = report
        guard copy.playing, var media = copy.media, media.time >= 0 else { return copy }
        let elapsed = max(0, now - recordedAt)
        guard elapsed > 0 else { return copy }
        let position = media.time + elapsed
        if media.duration > 0, media.duration.isFinite {
            media.time = min(media.duration, position)
        } else {
            media.time = position
        }
        copy.media = media
        return copy
    }
}

/// The application owns Chromium's system session. Its concealed helper
/// windows do not become the user's Now Playing application on macOS.
@MainActor
final class ChromiumNowPlaying {
    static let shared = ChromiumNowPlaying()
    private weak var owner: ChromiumPage?
    private var report = ChromiumMediaReport()
    private var installed = false
    private let center = MPNowPlayingInfoCenter.default()
    private let admission = ChromiumNowPlayingAdmission()
    private var commandEpoch = UUID()
    private var nativeToken: String?
    private var nativeTokens: [ObjectIdentifier: String] = [:]
    private var ownership = ChromiumPlaybackOwnership<ObjectIdentifier>()
    /// Each page's last report, so another page still playing can take the
    /// session over when its owner ends (`ended`). Weak: a page that went
    /// away without ending is dropped there.
    private struct Latest {
        weak var page: ChromiumPage?
        var cached: ChromiumCachedMediaReport
    }
    private var latest: [ObjectIdentifier: Latest] = [:]

    func receive(_ report: ChromiumMediaReport, page: ChromiumPage) {
        guard !Store.unitTests else { return }
        let now = CACurrentMediaTime()
        let key = ObjectIdentifier(page)
        var cached = latest[key]?.cached ?? ChromiumCachedMediaReport(report, at: now)
        if latest[key] != nil {
            cached.update(report, at: now)
        }
        latest[key] = Latest(page: page, cached: cached)
        let report = cached.advanced(at: now)
        var sessionChanged = false
        if let token = page.media.nativeSession?.token {
            sessionChanged = nativeTokens[key] != token
            nativeTokens[key] = token
        }
        // A page never heard (a muted preview, a session set up with nothing
        // playing) doesn't become macOS's Now Playing, nor take it over.
        let permitted = ownership.receive(key, playing: report.heard && (report.playing || report.audible),
                                          metadataAllowed: report.heard && !page.privateMode && !report.hideMetadata,
                                          sessionChanged: sessionChanged)
        guard permitted else {
            if owner === page { clearOwner() }
            return
        }
        if owner !== page { owner = page; commandEpoch = UUID() }
        if nativeToken != page.media.nativeSession?.token {
            nativeToken = page.media.nativeSession?.token; commandEpoch = UUID()
        }
        self.report = report
        guard report.media != nil || report.session != nil || report.audible else { ended(page); return }
        install()
        let session = report.session
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: session.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? page.title ?? "",
            MPMediaItemPropertyArtist: session?.artist ?? "",
            MPMediaItemPropertyAlbumTitle: session?.album ?? "",
            MPNowPlayingInfoPropertyPlaybackRate: report.playing ? 1.0 : 0.0,
        ]
        if let media = report.media {
            if media.time >= 0 { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = media.time }
            if media.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = media.duration }
        }
        center.nowPlayingInfo = info
        center.playbackState = report.playing || report.audible ? .playing : .paused
        refreshCommands(page)
        if let artwork = session?.artwork.first {
            let epoch = commandEpoch
            NowPlayingArtwork.load(artwork) { [weak self, weak page] found in
                guard let self, let page, self.owner === page, self.commandEpoch == epoch,
                      !page.privateMode, !self.report.hideMetadata,
                      self.report.session?.artwork.first == artwork, let found else { return }
                var info = self.center.nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = NowPlayingArtwork.item(found)
                self.center.nowPlayingInfo = info
            }
        }
    }

    func ended(_ page: ChromiumPage) {
        let key = ObjectIdentifier(page)
        nativeTokens.removeValue(forKey: key)
        latest.removeValue(forKey: key)
        // A page that went away without ending is dropped too, so it is
        // never named heir.
        for dead in latest.filter({ $0.value.page == nil }).keys {
            nativeTokens.removeValue(forKey: dead)
            latest.removeValue(forKey: dead)
            ownership.end(dead)
        }
        let heir = ownership.end(key)
        guard owner === page else { return }
        clearOwner()
        // Another page still playing takes macOS's Now Playing over now, as
        // if it had just started, rather than leaving it blank until that
        // page happens to report again.
        guard let heir, let next = latest[heir], let nextPage = next.page else { return }
        ownership.take(heir)
        receive(next.cached.advanced(at: CACurrentMediaTime()), page: nextPage)
    }

    /// WebKit owns its native system session. Invalidate CEF commands and
    /// metadata before yielding, while retaining CEF playback transition state.
    func yieldToWebKit() {
        ownership.cede()
        guard owner != nil else { return }
        clearOwner()
    }

    private func clearOwner() {
        ownership.cede()
        owner = nil; nativeToken = nil; commandEpoch = UUID()
        admission.update([], epoch: commandEpoch)
        let commands = MPRemoteCommandCenter.shared()
        let controls: [MPRemoteCommand] = [commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand,
            commands.nextTrackCommand, commands.previousTrackCommand, commands.changePlaybackPositionCommand]
        for command in controls { command.isEnabled = false }
        center.playbackState = .stopped
        center.nowPlayingInfo = nil
    }

    private func refreshCommands(_ page: ChromiumPage) {
        var allowed: Set<String>
        if page.media.nativeSessionKnown { allowed = page.media.nativeSession?.remoteCommands ?? [] }
        else {
            allowed = ["play", "pause", "toggle", "seekto"]
            if page.navigationTab?.tune?.next == true { allowed.insert("next") }
            if page.navigationTab?.tune?.previous == true { allowed.insert("previous") }
        }
        admission.update(allowed, epoch: commandEpoch)
        let commands = MPRemoteCommandCenter.shared()
        let controls: [(MPRemoteCommand, String)] = [(commands.playCommand, "play"), (commands.pauseCommand, "pause"),
            (commands.togglePlayPauseCommand, "toggle"), (commands.nextTrackCommand, "next"),
            (commands.previousTrackCommand, "previous"), (commands.changePlaybackPositionCommand, "seekto")]
        for (command, action) in controls { command.isEnabled = allowed.contains(action) }
    }

    private func install() {
        guard !installed else { return }
        installed = true
        let commands = MPRemoteCommandCenter.shared()
        for (command, action) in [(commands.playCommand, "play"), (commands.pauseCommand, "pause"),
                                   (commands.togglePlayPauseCommand, "toggle"),
                                   (commands.nextTrackCommand, "next"), (commands.previousTrackCommand, "previous")] {
            command.isEnabled = false
            command.addTarget { [weak self, admission = self.admission] _ in
                guard let epoch = admission.accepted(action) else { return .commandFailed }
                Task { @MainActor in self?.perform(action, epoch: epoch) }
                return .success
            }
        }
        commands.changePlaybackPositionCommand.isEnabled = false
        commands.changePlaybackPositionCommand.addTarget { [weak self, admission = self.admission] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent,
                  position.positionTime.isFinite, position.positionTime >= 0,
                  let epoch = admission.accepted("seekto") else { return .commandFailed }
            let time = position.positionTime
            Task { @MainActor in
                guard let self, self.commandEpoch == epoch, self.admission.accepted("seekto") == epoch else { return }
                self.owner?.mediaAction("seekto", value: time)
            }
            return .success
        }
    }

    private func perform(_ action: String, epoch: UUID) {
        guard commandEpoch == epoch, admission.accepted(action) == epoch, let page = owner, let tab = page.navigationTab, tab.builtPage === page else { return }
        if action == "next" || action == "previous" {
            tab.tuneWatch.skip(forward: action == "next")
            return
        }
        let play = action == "play" || (action == "toggle" && !report.playing && !report.audible)
        tab.tuneWatch.want(playing: play)
    }
}
