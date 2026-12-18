import Darwin
import Foundation

// Keep the provider conversation available when an agent changes accounts.

enum AgentCarry {
    enum Result: Equatable {
        /// Both accounts read the same store.
        case shared
        /// The next account already has the transcript to use.
        case present
        /// Copied into the next account's store.
        case copied
        /// No transcript to carry: the session never wrote one, or it's gone.
        case missing
    }

    /// Claude Code's folder name for a working folder.
    static func slug(_ folder: String) -> String {
        let real = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        return String(real.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    static func claudeFile(home: URL, folder: String, session: String) -> URL {
        home.appendingPathComponent("projects").appendingPathComponent(slug(folder)).appendingPathComponent(session + ".jsonl")
    }

    /// Foundation presents these system paths without /private even
    /// after resolving them. Use the physical root before O_NOFOLLOW_ANY
    /// so every user-controlled component is still checked by the kernel.
    private static func physical(_ url: URL) -> String {
        let path = url.path
        if path.hasPrefix("/var/folders/") || path.hasPrefix("/tmp/") { return "/private" + path }
        return path
    }

    /// Account homes can link their sessions folder to the shared store. A
    /// legacy import takes the actual store homes and follows no links.
    static func codexFile(home: URL, thread: String, linked: Bool = true, archivedOnly: Bool = false) -> URL? {
        let suffix = "-" + thread.lowercased() + ".jsonl"
        let folders = archivedOnly ? ["archived_sessions"] : ["sessions", "archived_sessions"]
        for top in folders {
            let folder = home.appendingPathComponent(top)
            let root = linked ? folder.resolvingSymlinksInPath() : folder
            let directory = open(physical(root), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard directory >= 0 else { continue }
            defer { close(directory) }
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in walk {
                let name = file.lastPathComponent
                let base = name.hasSuffix(".zst") ? name.dropLast(4) : name[...]
                guard base.lowercased().hasSuffix(suffix) else { continue }
                let stamp = String(base.dropLast(suffix.count))
                guard stamp.range(of: #"^rollout-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}$"#,
                                  options: .regularExpression) != nil else { continue }
                var info = stat()
                if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 { return file }
            }
        }
        return nil
    }

    /// Archived rollouts can be flat. Their timestamp still names the day
    /// Codex expects under sessions, including for compressed transcripts.
    private static func codexDay(_ file: URL) -> [String] {
        file.lastPathComponent.dropFirst("rollout-".count).prefix(10).split(separator: "-").map(String.init)
    }

    /// Old managed logins shared only sessions. A renewal can leave the
    /// completed task in a home no longer named by any PlanAccount.
    private static func managedArchive(thread: String, plans: URL, usual: URL) -> URL? {
        let manager = FileManager.default
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let root = open(physical(plans), flags)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let sessions = physical(usual.appendingPathComponent("sessions"))
        guard let names = try? manager.contentsOfDirectory(atPath: plans.path) else { return nil }
        for name in names.sorted() where name.hasPrefix("codex.") {
            // Renewal, Add Account and API key homes minted by PlanAccounts.
            let id = String(name.dropFirst("codex.".count))
            guard UUID(uuidString: id) != nil || id.range(of: #"^(key\.)?[0-9a-f]{6}$"#, options: .regularExpression) != nil else { continue }
            let directory = openat(root, name, flags)
            guard directory >= 0 else { continue }
            defer { close(directory) }
            let home = plans.appendingPathComponent(name, isDirectory: true)
            guard let target = try? manager.destinationOfSymbolicLink(atPath: home.appendingPathComponent("sessions").path),
                  target.hasPrefix("/"), physical(URL(fileURLWithPath: target, isDirectory: true)) == sessions else { continue }
            if let file = codexFile(home: home, thread: thread, linked: false, archivedOnly: true) { return file }
        }
        return nil
    }

    /// Resume a pre-isolation Yab thread once. A destination copy always wins,
    /// even if the external CLI later wrote more to its own version.
    static func importLegacyCodex(thread: String, from: URL, to: URL, plans: URL? = nil) -> Result {
        guard UUID(uuidString: thread) != nil else { return .missing }
        if codexFile(home: to, thread: thread, linked: false) != nil { return .present }
        guard let source = codexFile(home: from, thread: thread, linked: false)
                ?? plans.flatMap({ managedArchive(thread: thread, plans: $0, usual: from) }) else { return .missing }
        let input = open(physical(source), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard input >= 0 else { return .missing }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return .missing }

        // Open each component relative to its checked parent. A symlink in
        // the day path must never redirect a write outside Yab's store.
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        var directory = open(physical(to.deletingLastPathComponent()), flags)
        guard directory >= 0 else { return .missing }
        defer { close(directory) }
        for part in [to.lastPathComponent, "sessions"] + codexDay(source) {
            guard mkdirat(directory, part, 0o700) == 0 || errno == EEXIST else { return .missing }
            let next = openat(directory, part, flags)
            guard next >= 0 else { return .missing }
            close(directory)
            directory = next
        }
        let temporary = ".yab-carry-" + UUID().uuidString
        let output = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard output >= 0 else { return .missing }
        defer { unlinkat(directory, temporary, 0) }
        let copied = fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
        guard close(output) == 0, copied else { return .missing }
        if renameatx_np(directory, temporary, directory, source.lastPathComponent, UInt32(RENAME_EXCL)) == 0 {
            return .copied
        }
        return errno == EEXIST && codexFile(home: to, thread: thread, linked: false) != nil ? .present : .missing
    }

    /// Whether two account folders keep conversations in the same place.
    static func sameStore(_ cli: String, _ a: URL, _ b: URL) -> Bool {
        let name = cli == "codex" ? "sessions" : "projects"
        let one = a.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL.path
        let two = b.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL.path
        return one == two
    }

    /// Account switches can bring a legacy thread into Yab. Never write
    /// Yab's private copy back to a desktop login.
    static func carryCodex(thread: String, from: URL, to: URL, store: URL, usual: URL, plans: URL) -> Result {
        let intoYab = sameStore("codex", to, store)
        if sameStore("codex", from, store) { return intoYab ? .shared : .missing }
        if intoYab {
            guard sameStore("codex", from, usual) else { return .missing }
            return importLegacyCodex(thread: thread, from: usual, to: store, plans: plans)
        }
        return ensure(cli: "codex", session: thread, folder: "", from: from, to: to)
    }

    /// Makes `session` resumable from the account folder `to`, having been
    /// written under `from`. `folder` is the working folder it ran in
    /// (Claude's transcripts are filed by it).
    @discardableResult
    static func ensure(cli: String, session: String, folder: String, from: URL, to: URL) -> Result {
        let manager = FileManager.default
        if cli == "codex" {
            guard let source = codexFile(home: from, thread: session) else { return .missing }
            if sameStore(cli, from, to) { return .shared }
            if let there = codexFile(home: to, thread: session) {
                if there.pathExtension != source.pathExtension || newer(there, than: source) { return .present }
                return copy(source, to: there) ? .copied : .missing
            }
            let target = codexDay(source).reduce(to.appendingPathComponent("sessions")) { $0.appendingPathComponent($1) }
                .appendingPathComponent(source.lastPathComponent)
            return copy(source, to: target) ? .copied : .missing
        }
        let source = claudeFile(home: from, folder: folder, session: session)
        guard manager.fileExists(atPath: source.path) else { return .missing }
        if sameStore(cli, from, to) { return .shared }
        let target = claudeFile(home: to, folder: folder, session: session)
        var result = Result.present
        if !(manager.fileExists(atPath: target.path) && newer(target, than: source)) {
            guard copy(source, to: target) else { return .missing }
            result = .copied
        }
        // Long tool results it reads back on resume.
        let results = source.deletingPathExtension()
        var isFolder: ObjCBool = false
        if manager.fileExists(atPath: results.path, isDirectory: &isFolder), isFolder.boolValue {
            let there = target.deletingPathExtension()
            if !manager.fileExists(atPath: there.path) {
                try? manager.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? manager.copyItem(at: results, to: there)) != nil { result = .copied }
            }
        }
        return result
    }

    private static func newer(_ a: URL, than b: URL) -> Bool {
        let date = { (url: URL) in (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return date(a) >= date(b) && size(a) >= size(b)
    }

    /// Beside, then renamed into place: never half a file.
    private static func copy(_ source: URL, to target: URL) -> Bool {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let beside = target.deletingLastPathComponent().appendingPathComponent(".yab-carry-" + UUID().uuidString)
            try manager.copyItem(at: source, to: beside)
            if manager.fileExists(atPath: target.path) {
                _ = try manager.replaceItemAt(target, withItemAt: beside)
            } else {
                try manager.moveItem(at: beside, to: target)
            }
            return true
        } catch {
            return false
        }
    }

    /// Expands a non-empty config path, resolving a leading `~` against `user`.
    static func expandPath(_ raw: String, user: URL = AgentSetup.home) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return nil }
        if trimmed == "~" { return user }
        if trimmed.hasPrefix("~/") { return user.appendingPathComponent(String(trimmed.dropFirst(2))) }
        return URL(fileURLWithPath: trimmed)
    }

    /// The CLI's configured folder from `env` (`CLAUDE_CONFIG_DIR` or `CODEX_HOME`), if set.
    static func configDir(cli: String, env: [String: String], user: URL = AgentSetup.home) -> URL? {
        let key = cli == "codex" ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
        return env[key].flatMap { expandPath($0, user: user) }
    }

    /// An account's folder: its own, the CLI's configured folder, or its usual one.
    static func home(_ account: PlanAccount?, cli: String, user: URL = AgentSetup.home,
                     env: [String: String] = [:]) -> URL {
        if let home = account?.home.flatMap({ expandPath($0, user: user) }) { return home }
        if let configured = configDir(cli: cli, env: env, user: user) { return configured }
        return user.appendingPathComponent(cli == "codex" ? ".codex" : ".claude")
    }
}
