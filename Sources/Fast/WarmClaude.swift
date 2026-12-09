import Darwin
import Foundation
import YabStore

// One Claude Code kept running between asks (stream-json in and out), so an
// answer doesn't wait out its start: cold, Claude Code takes five to ten
// seconds before a word comes, nearly all of it its own start; kept warm,
// Haiku says a few words in about a second. Form drafts (FormDraft) and
// the names of ⌘-click folders (LinkFolders) each keep one. It goes after
// `idle` seconds without an ask or a warm, since each holds memory: Haiku's
// 127 MB footprint on adhd (208 MB resident).

@MainActor
final class WarmClaude {
    /// Where it runs and keeps its stderr, under Store.
    let room: String
    let idle: TimeInterval
    /// Answers after which it is started afresh, so a long day's turns
    /// don't make each ask slower; nil keeps one for as long as it runs.
    let turns: Int?
    /// Claude Code's arguments after -p and the stream-json ones: the model,
    /// the system prompt.
    let args: () -> [String]
    /// Set in its environment over the plan's.
    let env: [String: String]
    let tidy: Bool
    let background: Bool
    private let consent: ProviderConsent?
    private let resolveLaunch: (() async -> AgentLaunch?)?

    init(room: String, idle: TimeInterval, turns: Int? = nil, env: [String: String] = [:], tidy: Bool = false, background: Bool = false, consent: ProviderConsent? = nil, resolveLaunch: (() async -> AgentLaunch?)? = nil, args: @escaping () -> [String]) {
        self.room = room
        self.idle = idle
        self.turns = turns
        self.env = env
        self.tidy = tidy
        self.background = background
        self.consent = consent
        self.resolveLaunch = resolveLaunch
        self.args = args
        Self.instances.append(Weak(self))
        if !tidy {
            aiObserver = NotificationCenter.default.addObserver(forName: AIUse.changed, object: nil, queue: nil) { [weak self] _ in
                let check: @MainActor () -> Void = {
                    guard let self else { return }
                    let settings = self.permission?.settings ?? self.starting?.permit.settings ?? Store.settings
                    if self.permission?.valid == false || self.starting?.permit.valid == false || AIUse.level(in: settings) == .off {
                        self.stop()
                    }
                }
                if Thread.isMainThread { MainActor.assumeIsolated(check) }
                else { DispatchQueue.main.async { MainActor.assumeIsolated(check) } }
            }
        }
    }

    deinit {
        if let aiObserver { NotificationCenter.default.removeObserver(aiObserver) }
    }

    private final class Weak { weak var value: WarmClaude?; init(_ value: WarmClaude) { self.value = value } }
    private static var instances: [Weak] = []
    /// Revoking general provider consent does not revoke Tidy's own switch.
    static func revoke() { instances.forEach { if $0.value?.tidy != true { $0.value?.stop() } } }
    private nonisolated(unsafe) var aiObserver: NSObjectProtocol?
    private var permission: ProviderLaunchPermit?
    private var process: Process?
    private var writer: NonBlockingPipeWriter?
    private let writeQueue = DispatchQueue(label: "yab.warm-claude.write", qos: .utility)
    /// A request's place in line. Claude Code answers in the order it is
    /// asked, so one given up on keeps its place, empty, and its late answer
    /// is dropped rather than handed to the next ask.
    private final class Waiter {
        var done: ((String?) -> Void)?
        init(_ done: @escaping (String?) -> Void) { self.done = done }
    }
    private var waiting: [Waiter] = []
    /// Starts asked for while one is on its way: they all hear that one.
    private struct Opening {
        let id: UUID
        let permit: ProviderLaunchPermit
        var callbacks: [(Bool) -> Void]
    }
    private var starting: Opening?
    private var stopping: DispatchWorkItem?
    private var buffer = Data()
    private var answered = 0
    /// Whether it can be had at all: Claude Code found, and not given up on.
    private(set) var usable = true
    /// What happened last, for the bench: "started", "no claude", "ended", "timed out".
    private(set) var said = ""
    var running: Bool { process?.isRunning ?? false }
    var asked: Int { waiting.filter { $0.done != nil }.count }

    /// The answer's text, or nil when it can't be had or takes longer than
    /// `within` seconds.
    func ask(_ text: String, within: TimeInterval, admission: AIUse.BackgroundPermit? = nil, done: @escaping (String?) -> Void) {
        guard usable else { return done(nil) }
        start(admission: admission) { [weak self] ok in
            guard let self else { return }
            guard ok else { return done(nil) }
            let waiter = Waiter(done)
            // Too long: this ask hears nothing, and its answer, if it
            // comes, is dropped where it stands in line.
            DispatchQueue.main.asyncAfter(deadline: .now() + within) { [weak self, weak waiter] in
                guard let waiter, let done = waiter.done else { return }
                waiter.done = nil
                self?.said = "timed out"
                done(nil)
            }
            self.waiting.append(waiter)
            self.send(text)
        }
    }

    func ask(_ text: String, within: TimeInterval, admission: AIUse.BackgroundPermit? = nil) async -> String? {
        await withCheckedContinuation { go in ask(text, within: within, admission: admission) { go.resume(returning: $0) } }
    }

    /// Started ahead of the first ask; nothing is asked yet, and the idle
    /// time begins again.
    func warm() {
        guard usable else { return }
        start { _ in }
    }

    private func start(admission: AIUse.BackgroundPermit? = nil, _ ready: @escaping (Bool) -> Void) {
        // Claude Code runs unasked here: only once you connected it (a
        // test world's stand-in aside).
        guard !background || admission != nil else { return ready(false) }
        let permission = tidy ? ProviderLaunchPermit.forTidy("claude") : (consent ?? ProviderConsent.shared).permit("claude")
        let scoped: ProviderLaunchPermit?
        if let admission { scoped = permission?.forBackground(admission) } else { scoped = permission }
        guard let permit = scoped, permit.valid, (tidy || AIUse.level(in: permit.settings) != .off) else { return ready(false) }
        if background, process?.isRunning == true, self.permission?.valid != true { stop() }
        stopping?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        stopping = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idle, execute: work)
        if let process, process.isRunning { return ready(true) }
        // One process at a time: a second start while the first is on its
        // way waits for it, instead of launching another.
        if let opening = starting {
            if opening.permit.valid { starting?.callbacks.append(ready); return }
            starting = nil
            opening.callbacks.forEach { $0(false) }
        }
        let turn = UUID()
        starting = Opening(id: turn, permit: permit, callbacks: [ready])
        let ready: (Bool) -> Void = { [weak self] ok in
            guard let self, self.starting?.id == turn else { return }
            let all = self.starting?.callbacks ?? []
            self.starting = nil
            all.forEach { $0(ok) }
        }
        Task { @MainActor [weak self] in
            let resolvedLaunch: AgentLaunch?
            if let resolveLaunch = self?.resolveLaunch {
                resolvedLaunch = await resolveLaunch()
            } else {
                let found = await AgentLaunch.environment()
                resolvedLaunch = AgentLaunch.resolve("claude", in: found)
            }
            guard let self else { return }
            guard self.starting?.id == turn else { return }
            guard permit.valid else { return ready(false) }
            // The copy, account and environment a chat on Claude starts with.
            guard let launch = resolvedLaunch else {
                self.said = "no claude"
                self.usable = false
                return ready(false)
            }
            let process = Process()
            let args = [
                "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--no-session-persistence", "--tools", "", "--strict-mcp-config",
            ] + self.args()
            Agents.throughShell(process, launch.binary, args)
            process.environment = AgentCopies.environment(for: launch.binary, base: launch.env.merging(self.env) { $1 })
            let room = Store.file(self.room)
            try? FileManager.default.createDirectory(at: room, withIntermediateDirectories: true)
            process.currentDirectoryURL = room
            let out = Pipe(), into = Pipe()
            process.standardOutput = out
            // What it says there, the last run's only, for when answers don't come.
            let log = room.appendingPathComponent("stderr.log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            process.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
            process.standardInput = into
            out.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                guard let process else { return }
                DispatchQueue.main.async { self?.heard(data, from: process, permit: permit) }
            }
            process.terminationHandler = { [weak self] ended in
                DispatchQueue.main.async {
                    // Only the process in use: one stopped earlier has
                    // nothing of the line waiting on it now.
                    guard let self, self.process === ended else { return }
                    self.said = "ended"
                    let left = self.waiting
                    self.waiting = []
                    let closing = self.writer
                    self.process = nil
                    self.writer = nil
                    closing?.cancel()
                    left.forEach { $0.done?(nil) }
                }
            }
            self.buffer = Data()
            self.answered = 0
            do {
                guard try permit.start(process) else { return ready(false) }
                self.permission = permit
            } catch {
                self.said = "couldn't start \(launch.binary): \(error.localizedDescription)"
                return ready(false)
            }
            self.said = "started \(launch.binary)"
            self.process = process
            self.writer = NonBlockingPipeWriter(handle: into.fileHandleForWriting, queue: self.writeQueue, permission: permit) { [weak self, weak process] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let process, self.process === process else { return }
                        self.stop()
                    }
                }
            }
            ready(true)
        }
    }

    private func send(_ text: String) {
        guard let permission, permission.valid, (tidy || AIUse.level(in: permission.settings) != .off) else { stop(); return }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
        guard var line = try? JSONSerialization.data(withJSONObject: message), let writer else { return }
        line.append(0x0A)
        writer.enqueue(line)
    }

    private func heard(_ data: Data, from process: Process, permit: ProviderLaunchPermit) {
        // An old pipe may deliver after its process was replaced. It must
        // neither answer a new waiter's request nor stop the new process.
        guard self.process === process else { return }
        guard permit.valid, permission?.valid == true, (tidy || AIUse.level(in: permit.settings) != .off) else { stop(); return }
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<end]
            buffer.removeSubrange(buffer.startIndex...end)
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  event["type"] as? String == "result" else { continue }
            answered += 1
            guard !waiting.isEmpty else { continue }
            waiting.removeFirst().done?(event["result"] as? String ?? "")
        }
        // Enough turns and nothing in line: a fresh one, warm at once.
        if let turns, answered >= turns, waiting.isEmpty {
            stop()
            warm()
        }
    }

    func stop() {
        let opening = starting
        starting = nil
        opening?.callbacks.forEach { $0(false) }
        stopping?.cancel()
        let closing = writer
        let ending = process
        process = nil
        writer = nil
        closing?.cancel()
        if let ending { Shell.end(ending, grace: 2) }
        let left = waiting
        waiting = []
        left.forEach { $0.done?(nil) }
    }
}

/// Cancellable, nonblocking pipe writer for WarmClaude's stdin. Each write
/// chunk runs inside `permission.perform(_:)` with `O_NONBLOCK` set on the
/// descriptor, so consent and AIUse locks are never held while waiting for
/// kernel pipe space and turning AI off stops any remaining prompt bytes from
/// being written.
private final class NonBlockingPipeWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let queue: DispatchQueue
    private let permission: ProviderLaunchPermit
    private let onFailure: @Sendable () -> Void
    private var source: DispatchSourceWrite?
    private var sourceSuspended = true
    private var pending: [Data] = []
    private var offset = 0
    private var closed = false

    init(handle: FileHandle, queue: DispatchQueue, permission: ProviderLaunchPermit, onFailure: @escaping @Sendable () -> Void) {
        self.handle = handle
        self.queue = queue
        self.permission = permission
        self.onFailure = onFailure
        let fd = handle.fileDescriptor
        // Return EPIPE instead of raising SIGPIPE if the child exits mid-write.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { [handle] in try? handle.close() }
        self.source = source
    }

    func enqueue(_ data: Data) {
        queue.async { [self] in
            guard !closed else { return }
            pending.append(data)
            drain()
        }
    }

    func cancel() {
        queue.async { [self] in close(notify: false) }
    }

    private func drain() {
        guard !closed else { return }
        while !pending.isEmpty {
            let chunk = pending[0]
            guard !chunk.isEmpty else { pending.removeFirst(); offset = 0; continue }
            var written = 0
            var err: Int32 = 0
            var aiOff = false
            let allowed = permission.perform {
                if !permission.tidy && AIUse.level(in: permission.settings) == .off {
                    aiOff = true
                    return
                }
                chunk.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    let n = Darwin.write(handle.fileDescriptor, base.advanced(by: offset), chunk.count - offset)
                    if n >= 0 { written = n } else { err = errno }
                }
            }
            guard allowed, !aiOff else {
                close(notify: true)
                return
            }
            if written > 0 {
                if offset == 0 { ConsentAudit.record("provider.helper-message") }
                offset += written
                if offset >= chunk.count {
                    pending.removeFirst()
                    offset = 0
                }
                continue
            }
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK {
                resumeSource()
                return
            }
            close(notify: true)
            return
        }
        suspendSource()
    }

    private func resumeSource() {
        guard sourceSuspended, let source else { return }
        sourceSuspended = false
        source.resume()
    }

    private func suspendSource() {
        guard !sourceSuspended, let source else { return }
        sourceSuspended = true
        source.suspend()
    }

    private func close(notify: Bool) {
        guard !closed else { return }
        closed = true
        pending.removeAll()
        offset = 0
        if let source {
            self.source = nil
            source.cancel()
            if sourceSuspended {
                sourceSuspended = false
                source.resume()
            }
        } else {
            try? handle.close()
        }
        if notify { onFailure() }
    }

    deinit {
        if let source {
            source.cancel()
            if sourceSuspended { source.resume() }
        }
    }
}
