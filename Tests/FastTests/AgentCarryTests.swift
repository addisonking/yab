import Foundation
import Testing
@testable import Fast

// A conversation carried between two accounts' folders, laid out as Claude
// Code 2.1.287 and Codex 0.157.0 lay them out.
@Suite(.serialized)
struct AgentCarryTests {
    func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("code-carry-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    @Test func claudesSlugIsTheRealPathWithEveryOtherCharacterADash() {
        #expect(AgentCarry.slug("/Users/me/Documents/GitHub/fast") == "-Users-me-Documents-GitHub-fast")
        #expect(AgentCarry.slug("/Users/me/my.app_x") == "-Users-me-my-app-x")
    }

    @Test func linkedFoldersShareTheTranscript() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let usual = root.appendingPathComponent("usual"), extra = root.appendingPathComponent("extra")
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let file = AgentCarry.claudeFile(home: usual, folder: work.path, session: "s1")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: file)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: extra.appendingPathComponent("projects"), withDestinationURL: usual.appendingPathComponent("projects"))
        #expect(AgentCarry.ensure(cli: "claude", session: "s1", folder: work.path, from: usual, to: extra) == .shared)
    }

    @Test func anUnlinkedFolderGetsACopyWithItsToolResults() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let usual = root.appendingPathComponent("usual"), extra = root.appendingPathComponent("extra")
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let file = AgentCarry.claudeFile(home: usual, folder: work.path, session: "s2")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"type\":\"user\"}\n".utf8).write(to: file)
        let results = file.deletingPathExtension().appendingPathComponent("tool-results")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try Data("long".utf8).write(to: results.appendingPathComponent("a.txt"))
        #expect(AgentCarry.ensure(cli: "claude", session: "s2", folder: work.path, from: usual, to: extra) == .copied)
        let there = AgentCarry.claudeFile(home: extra, folder: work.path, session: "s2")
        #expect(try String(contentsOf: there, encoding: .utf8) == "{\"type\":\"user\"}\n")
        #expect(FileManager.default.fileExists(atPath: there.deletingPathExtension().appendingPathComponent("tool-results/a.txt").path))
        // Again: already there, nothing written.
        #expect(AgentCarry.ensure(cli: "claude", session: "s2", folder: work.path, from: usual, to: extra) == .present)
    }

    @Test func aLongerTranscriptReplacesAnOlderCopy() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b"), work = root.appendingPathComponent("w")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let old = AgentCarry.claudeFile(home: b, folder: work.path, session: "s")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("1\n".utf8).write(to: old)
        let new = AgentCarry.claudeFile(home: a, folder: work.path, session: "s")
        try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("1\n2\n3\n".utf8).write(to: new)
        #expect(AgentCarry.ensure(cli: "claude", session: "s", folder: work.path, from: a, to: b) == .copied)
        #expect(try String(contentsOf: old, encoding: .utf8) == "1\n2\n3\n")
    }

    @Test func noTranscriptIsSaid() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AgentCarry.ensure(cli: "claude", session: "none", folder: root.path, from: root.appendingPathComponent("a"), to: root.appendingPathComponent("b")) == .missing)
        #expect(AgentCarry.ensure(cli: "codex", session: "none", folder: root.path, from: root.appendingPathComponent("a"), to: root.appendingPathComponent("b")) == .missing)
    }

    @Test func codexRolloutsKeepTheirDayFolder() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let usual = root.appendingPathComponent("usual"), extra = root.appendingPathComponent("extra")
        let day = usual.appendingPathComponent("sessions/2026/10/04")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let id = "01a0fa90-22c1-7431-b7cc-fa67363bf297"
        try Data("{\"type\":\"session_meta\"}\n".utf8).write(to: day.appendingPathComponent("rollout-2026-10-04T20-02-25-\(id).jsonl"))
        #expect(AgentCarry.codexFile(home: usual, thread: id) != nil)
        #expect(AgentCarry.ensure(cli: "codex", session: id, folder: "/", from: usual, to: extra) == .copied)
        let there = extra.appendingPathComponent("sessions/2026/10/04/rollout-2026-10-04T20-02-25-\(id).jsonl")
        #expect(FileManager.default.fileExists(atPath: there.path))
        #expect(AgentCarry.codexFile(home: extra, thread: id) != nil)
    }

    private let legacyThread = "01a0fa90-22c1-7431-b7cc-fa67363bf297"
    private var rollout: String { "rollout-2026-10-04T20-02-25-\(legacyThread).jsonl" }
    private let day = "sessions/2026/10/04"

    @Test func importsOnlyTheRequestedCodexThreadAndNeverReplacesIt() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("usual"), new = root.appendingPathComponent("codex")
        let source = old.appendingPathComponent(day)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent(rollout)
        try Data("first\n".utf8).write(to: file)
        try Data("other\n".utf8).write(to: source.appendingPathComponent(rollout.replacingOccurrences(of: legacyThread, with: UUID().uuidString)))
        try Data("index\n".utf8).write(to: old.appendingPathComponent("session_index.jsonl"))
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread.uppercased(), from: old, to: new) == .copied)
        let target = new.appendingPathComponent(day)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [rollout])
        #expect(try FileManager.default.contentsOfDirectory(atPath: new.path) == ["sessions"])
        try Data("longer external copy\n".utf8).write(to: file)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .present)
        #expect(try String(contentsOf: target.appendingPathComponent(rollout), encoding: .utf8) == "first\n")
        try FileManager.default.removeItem(at: file)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .present)
    }

    @Test(arguments: ["archived_sessions", "archived_sessions/2026/10/04", "sessions/2026/10/04"])
    func compressedCodexRolloutsResumeInTheirActiveDay(_ path: String) throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("usual"), new = root.appendingPathComponent("codex")
        let folder = old.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = rollout + ".zst"
        let bytes = Data([0x28, 0xb5, 0x2f, 0xfd, 0x20, 3, 0x19, 0, 0, 0x7b, 0x7d, 0x0a])
        try bytes.write(to: folder.appendingPathComponent(name))
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .copied)
        let target = new.appendingPathComponent(day).appendingPathComponent(name)
        #expect(try Data(contentsOf: target) == bytes)
        // The directory enumerator can spell /var/folders as /private/var/folders.
        let found = try #require(AgentCarry.codexFile(home: new, thread: legacyThread))
        let identity = try #require(found.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
        let targetID = try #require(target.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
        #expect(identity.isEqual(targetID))
        // A differing extension and timestamp must still count as the same thread.
        try FileManager.default.createDirectory(at: old.appendingPathComponent(day), withIntermediateDirectories: true)
        try Data("legacy\n".utf8).write(to: old.appendingPathComponent(day).appendingPathComponent(rollout))
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .present)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == [name])
    }

    @Test(arguments: ["codex.4bd5cf", "codex.key.aac789", "codex.97a1ba33-3761-4546-9277-c9b3963ba305"])
    func renewedCodexLoginRecoversOnlyItsRequestedTaskFromAnOldHome(_ name: String) throws {
        let manager = FileManager.default
        let root = try scratch()
        defer { try? manager.removeItem(at: root) }
        let usual = root.appendingPathComponent(".codex"), store = root.appendingPathComponent("codex")
        let plans = root.appendingPathComponent("plans"), old = plans.appendingPathComponent(name)
        let sessions = usual.appendingPathComponent("sessions"), archive = old.appendingPathComponent("archived_sessions")
        try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
        try manager.createDirectory(at: archive, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: old.appendingPathComponent("sessions"), withDestinationURL: sessions)
        let source = archive.appendingPathComponent(rollout)
        try Data("completed task\n".utf8).write(to: source)
        try Data("other\n".utf8).write(to: archive.appendingPathComponent(rollout.replacingOccurrences(of: legacyThread, with: UUID().uuidString)))
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: usual, to: store) == .missing)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: usual, to: store, plans: plans) == .copied)
        let target = store.appendingPathComponent(day)
        #expect(try manager.contentsOfDirectory(atPath: target.path) == [rollout])
        #expect(try String(contentsOf: source, encoding: .utf8) == "completed task\n")
        try Data("later external edit\n".utf8).write(to: source)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: usual, to: store, plans: plans) == .present)
        #expect(try String(contentsOf: target.appendingPathComponent(rollout), encoding: .utf8) == "completed task\n")
    }

    @Test func codexImportSkipsUnrelatedAndRedirectedAccountArchives() throws {
        let manager = FileManager.default
        let root = try scratch()
        defer { try? manager.removeItem(at: root) }
        let usual = root.appendingPathComponent(".codex"), store = root.appendingPathComponent("codex")
        let plans = root.appendingPathComponent("plans"), sessions = usual.appendingPathComponent("sessions")
        try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
        let unrelated = plans.appendingPathComponent("codex.backup")
        let redirected = plans.appendingPathComponent("codex.000001")
        let recent = plans.appendingPathComponent("codex.000002")
        for home in [unrelated, redirected, recent] {
            try manager.createDirectory(at: home, withIntermediateDirectories: true)
            let target = home == recent ? store.appendingPathComponent("sessions") : sessions
            try manager.createSymbolicLink(at: home.appendingPathComponent("sessions"), withDestinationURL: target)
        }
        for home in [unrelated, recent] {
            let archive = home.appendingPathComponent("archived_sessions")
            try manager.createDirectory(at: archive, withIntermediateDirectories: true)
            try Data("other\n".utf8).write(to: archive.appendingPathComponent(rollout))
        }
        try manager.createSymbolicLink(at: plans.appendingPathComponent("codex.000003"), withDestinationURL: unrelated)
        try manager.createSymbolicLink(at: redirected.appendingPathComponent("archived_sessions"),
                                       withDestinationURL: unrelated.appendingPathComponent("archived_sessions"))
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: usual, to: store, plans: plans) == .missing)
        #expect(!manager.fileExists(atPath: store.path))
    }

    @Test func codexImportRejectsInvalidThreadsAndUnrelatedNames() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("usual"), new = root.appendingPathComponent("codex")
        let folder = old.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["rollout-other-\(legacyThread).jsonl", rollout + ".bak", rollout.replacingOccurrences(of: legacyThread, with: "t9")] {
            try Data("ignored\n".utf8).write(to: folder.appendingPathComponent(name))
        }
        for thread in ["t9", "../" + legacyThread, legacyThread] {
            #expect(AgentCarry.importLegacyCodex(thread: thread, from: old, to: new) == .missing)
        }
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }

    @Test func codexImportDoesNotFollowLinksOutOfEitherStore() throws {
        let manager = FileManager.default
        let root = try scratch()
        defer { try? manager.removeItem(at: root) }
        let old = root.appendingPathComponent("usual"), new = root.appendingPathComponent("codex")
        let outside = root.appendingPathComponent("outside")
        let folder = old.appendingPathComponent(day)
        for dir in [outside, folder, new.appendingPathComponent("sessions")] {
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let file = folder.appendingPathComponent(rollout), other = outside.appendingPathComponent(rollout)
        try Data("unrelated\n".utf8).write(to: other)
        try manager.createSymbolicLink(at: file, withDestinationURL: other)
        try manager.createSymbolicLink(at: old.appendingPathComponent("archived_sessions"), withDestinationURL: outside)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .missing)
        try manager.removeItem(at: file)
        try Data("thread\n".utf8).write(to: file)
        try manager.createSymbolicLink(at: new.appendingPathComponent("sessions/2026"), withDestinationURL: outside)
        #expect(AgentCarry.importLegacyCodex(thread: legacyThread, from: old, to: new) == .missing)
        #expect(try manager.contentsOfDirectory(atPath: outside.path) == [rollout])
    }

    @Test func codexAccountSwitchesKeepDivergentDesktopAndYabCopiesSeparate() throws {
        let manager = FileManager.default
        let root = try scratch()
        defer { try? manager.removeItem(at: root) }
        let usual = root.appendingPathComponent(".codex"), store = root.appendingPathComponent("codex")
        let plans = root.appendingPathComponent("plans")
        let old = plans.appendingPathComponent("codex.402baf"), managed = plans.appendingPathComponent("codex.048aba")
        func carry(_ from: URL, _ to: URL) -> AgentCarry.Result {
            AgentCarry.carryCodex(thread: legacyThread, from: from, to: to, store: store, usual: usual, plans: plans)
        }
        for (account, base) in [(old, usual), (managed, store)] {
            try manager.createDirectory(at: account, withIntermediateDirectories: true)
            let sessions = base.appendingPathComponent("sessions")
            try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
            try manager.createSymbolicLink(at: account.appendingPathComponent("sessions"), withDestinationURL: sessions)
        }
        let archive = old.appendingPathComponent("archived_sessions")
        try manager.createDirectory(at: archive, withIntermediateDirectories: true)
        let original = archive.appendingPathComponent(rollout)
        try Data("archived\n".utf8).write(to: original)
        #expect(carry(old, managed) == .copied)
        let local = store.appendingPathComponent(day).appendingPathComponent(rollout)
        #expect(try String(contentsOf: local, encoding: .utf8) == "archived\n")
        #expect(carry(managed, store) == .shared)

        let desktop = usual.appendingPathComponent(day).appendingPathComponent(rollout)
        try manager.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("desktop\n".utf8).write(to: desktop)
        try Data("private Yab continuation\n".utf8).write(to: local)
        #expect(carry(managed, usual) == .missing)
        #expect(carry(store, old) == .missing)
        #expect(try String(contentsOf: desktop, encoding: .utf8) == "desktop\n")
        #expect(try String(contentsOf: original, encoding: .utf8) == "archived\n")
        try Data("a newer and much longer desktop continuation\n".utf8).write(to: desktop)
        #expect(carry(usual, managed) == .present)
        #expect(try String(contentsOf: local, encoding: .utf8) == "private Yab continuation\n")
        #expect(carry(usual, old) == .shared)
    }

    @Test func codexSwitchNeverExportsToAnAbsentHomeOrImportsAnUnknownStore() throws {
        let manager = FileManager.default
        let root = try scratch()
        defer { try? manager.removeItem(at: root) }
        let usual = root.appendingPathComponent(".codex"), store = root.appendingPathComponent("codex")
        let other = root.appendingPathComponent("other"), plans = root.appendingPathComponent("plans")
        for home in [store, other] {
            let folder = home.appendingPathComponent(day)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("thread\n".utf8).write(to: folder.appendingPathComponent(rollout))
        }
        #expect(AgentCarry.carryCodex(thread: legacyThread, from: store, to: usual, store: store, usual: usual, plans: plans) == .missing)
        #expect(!manager.fileExists(atPath: usual.path))
        #expect(AgentCarry.carryCodex(thread: legacyThread, from: other, to: store, store: store, usual: usual, plans: plans) == .missing)
        try manager.removeItem(at: store.appendingPathComponent(day).appendingPathComponent(rollout))
        #expect(AgentCarry.carryCodex(thread: legacyThread, from: other, to: store, store: store, usual: usual, plans: plans) == .missing)
        #expect(AgentCarry.codexFile(home: store, thread: legacyThread) == nil)
    }

    @Test func codexWithLinkedSessionsIsShared() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let usual = root.appendingPathComponent("usual"), extra = root.appendingPathComponent("extra")
        let day = usual.appendingPathComponent("sessions/2026/10/04")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try Data("x\n".utf8).write(to: day.appendingPathComponent("rollout-2026-10-04T01-00-00-t9.jsonl"))
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: extra.appendingPathComponent("sessions"), withDestinationURL: usual.appendingPathComponent("sessions"))
        #expect(AgentCarry.ensure(cli: "codex", session: "t9", folder: "/", from: usual, to: extra) == .shared)
    }

    @Test func anAccountsHomeIsItsOwnFolderOrTheUsualOne() {
        let user = URL(fileURLWithPath: "/Users/me")
        #expect(AgentCarry.home(nil, cli: "claude", user: user).path == "/Users/me/.claude")
        #expect(AgentCarry.home(nil, cli: "codex", user: user).path == "/Users/me/.codex")
        #expect(AgentCarry.home(nil, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": "/custom/claude"]).path == "/custom/claude")
        #expect(AgentCarry.home(nil, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": "~/my-claude"]).path == "/Users/me/my-claude")
        #expect(AgentCarry.home(nil, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": ""]).path == "/Users/me/.claude")
        #expect(AgentCarry.home(nil, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": "   \n"]).path == "/Users/me/.claude")
        #expect(AgentCarry.home(nil, cli: "codex", user: user, env: ["CODEX_HOME": "~/my-codex"]).path == "/Users/me/my-codex")
        let extra = PlanAccount(id: "claude.x", cli: "claude", home: "/tmp/plans/claude.x")
        #expect(AgentCarry.home(extra, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": "/custom/claude"]).path == "/tmp/plans/claude.x")
    }

    @MainActor @Test func planAccountsUsualHomeRespectsClaudeConfigDir() {
        let user = URL(fileURLWithPath: "/Users/me")
        #expect(PlanAccounts.usualHome("claude", user: user, env: [:]).path == "/Users/me/.claude")
        #expect(PlanAccounts.usualHome("claude", user: user, env: ["CLAUDE_CONFIG_DIR": "/opt/claude-cfg"]).path == "/opt/claude-cfg")
        #expect(PlanAccounts.usualHome("claude", user: user, env: ["CLAUDE_CONFIG_DIR": "~/.config/claude"]).path == "/Users/me/.config/claude")
        #expect(PlanAccounts.usualHome("claude", user: user, env: ["CLAUDE_CONFIG_DIR": ""]).path == "/Users/me/.claude")
        #expect(PlanAccounts.usualHome("codex", user: user, env: ["CODEX_HOME": "/opt/codex"]).path == "/opt/codex")
    }

    @MainActor @Test func claudeConfigDirIsRespectedWhenCarryingATranscript() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let custom = root.appendingPathComponent("custom-claude")
        let extra = root.appendingPathComponent("extra-claude")
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let priorCached = Shell.cached
        Shell.cached = nil
        defer { Shell.cached = priorCached }

        let user = URL(fileURLWithPath: "/Users/me")
        #expect(AgentCarry.home(nil, cli: "claude", user: user, env: ["CLAUDE_CONFIG_DIR": custom.path]).path == custom.path)

        let transcript = AgentCarry.claudeFile(home: custom, folder: work.path, session: "s-custom")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"type\":\"user\"}\n".utf8).write(to: transcript)

        let session = Agents.Session(id: "sess-1", cli: "claude", name: "Claude", prompt: "hi", state: .running)
        session.thread = "s-custom"
        session.full = true
        session.folder = work.path
        session.env = ["CLAUDE_CONFIG_DIR": custom.path]
        let next = PlanAccount(id: "claude.extra", cli: "claude", home: extra.path)

        let carried = Agents.carry(session, from: "claude", to: next)
        #expect(carried == .copied)
        #expect(FileManager.default.fileExists(atPath: AgentCarry.claudeFile(home: extra, folder: work.path, session: "s-custom").path))
    }

    @MainActor @Test func loginShellDiscoveryPreservesClaudeConfigDir() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let custom = root.appendingPathComponent("my-claude-config")
        let shell = root.appendingPathComponent("login-shell")
        try """
        #!/bin/sh
        export CLAUDE_CONFIG_DIR="\(custom.path)"
        eval "$2"
        """.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)

        let env = ["HOME": root.path, "SHELL": shell.path, "PATH": "/usr/bin:/bin"]
        let found = await Shell.discover(environment: env, resolvingLogin: true)
        #expect(found.env["CLAUDE_CONFIG_DIR"] == custom.path)

        // When launched from inside Claude Code, do not inherit the parent session's CLAUDE_CONFIG_DIR.
        let nested = await Shell.discover(
            environment: ["HOME": root.path, "SHELL": shell.path, "PATH": "/usr/bin:/bin",
                          "CLAUDECODE": "1", "CLAUDE_CONFIG_DIR": "/parent/session"],
            resolvingLogin: false
        )
        #expect(nested.env["CLAUDE_CONFIG_DIR"] == nil)

        // When the login shell clears CLAUDE_CONFIG_DIR, do not fall back to an inherited value.
        let clearingShell = root.appendingPathComponent("clearing-shell")
        try """
        #!/bin/sh
        unset CLAUDE_CONFIG_DIR
        eval "$2"
        """.write(to: clearingShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: clearingShell.path)
        let cleared = await Shell.discover(
            environment: ["HOME": root.path, "SHELL": clearingShell.path, "PATH": "/usr/bin:/bin",
                          "CLAUDE_CONFIG_DIR": custom.path],
            resolvingLogin: true
        )
        #expect(cleared.env["CLAUDE_CONFIG_DIR"] == nil)
    }
}
