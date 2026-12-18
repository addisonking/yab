import Foundation
import Testing
@testable import Fast

@MainActor
struct ProviderStartupTests {
    private let startup = "Error: failed to initialize sqlite state runtime under /tmp/test: timed out waiting for state db backfill at /tmp/test after 30s (status: running)"

    @Test func anInterruptedLocalIndexIsNotNetworkLoss() {
        let error = ChatProblem(startup, agent: "ChatGPT")
        #expect(error.kind == .stopped)
        #expect(error.recovery == .retry)
        #expect(error.said == nil)
        #expect(error.diagnostics.contains("backfill"))
        #expect(ChatProblem("Connection timed out", agent: "ChatGPT").kind == .network)
        #expect(!PlanAccounts.signedOutWords(startup))
        #expect(!PlanAccounts.signedOutWords("Your token could not be refreshed because the connection timed out."))
        #expect(PlanAccounts.signedOutWords("Your access token could not be refreshed because your refresh token was revoked."))
    }

    @Test func backfillDoesNotOpenAnEmptyReplacementThread() {
        let (server, wire) = CodexServerTests.opened(thread: "OLD")
        _ = server.heard(["id": wire.last["id"]!, "error": ["message": "no archived rollout found"]])
        let heard = server.heard(["id": wire.last["id"]!, "error": ["message": startup]])
        #expect(!wire.methods().contains("thread/start"))
        guard case .failed(let message, true) = heard.first else {
            Issue.record("Expected the original error"); return
        }
        #expect(message == startup)
    }

    @Test func managedThreadNeverFallsBackToAnEmptyChat() {
        let (server, wire) = CodexServerTests.server()
        server.open(thread: "saved", fork: nil, instructions: "", cwd: "/room", requireHistory: true)
        server.say("A follow-up")
        _ = server.heard(["id": wire.last["id"]!, "result": [:]])
        _ = server.heard(["id": wire.last["id"]!, "error": ["message": "no archived rollout found"]])
        let heard = server.heard(["id": wire.last["id"]!, "error": ["message": "no rollout"]])
        guard case .failed(_, true) = heard.first else { Issue.record("Expected a failed resume"); return }
        #expect(wire.methods().last == "thread/resume")
        #expect(!wire.methods().contains("thread/start") && !wire.methods().contains("turn/start"))
    }

    @Test func aManagedChatSkipsAnEarlierLegacyAccountAndStopsWhenSpent() throws {
        let fixture = IsolatedProviderConsent("codex")
        defer { fixture.close() }
        let name = "ProviderStartupTests." + UUID().uuidString
        let settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let plans = PlanAccounts(settings: settings, consent: fixture.consent)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = root.appendingPathComponent("store")
        let home = root.appendingPathComponent("new")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        PlanAccounts.linkCodexHistory(home: home, store: store)
        plans.acceptSignIn(PlanAccount(id: "codex.desktop", cli: "codex", email: "desktop@example.test"), replacing: "codex")
        let managed = plans.acceptSignIn(PlanAccount(id: "codex.new", cli: "codex", home: home.path,
                                                    email: "managed@example.test"), replacing: "codex")
        let ordinary = plans.excludingOtherCodexStores([], keeping: nil)
        #expect(plans.pick("codex", skipping: ordinary)?.id == "codex")
        let protected = plans.excludingOtherCodexStores([], keeping: store)
        #expect(plans.pick("codex", skipping: protected)?.id == managed.id)
        let spent = plans.excludingOtherCodexStores([managed.id], keeping: store)
        #expect(plans.pick("codex", skipping: spent) == nil)
        #expect(!plans.hasRoom("codex", skipping: spent))
    }

    @Test func loginHomesShareOnlyBrowserHistoryAndKeepExistingFolders() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = root.appendingPathComponent("codex")
        for name in ["first", "next"] {
            let home = root.appendingPathComponent(name)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            PlanAccounts.linkCodexHistory(home: home, store: store)
            for child in ["sessions", "archived_sessions"] {
                #expect(home.appendingPathComponent(child).resolvingSymlinksInPath().path == store.appendingPathComponent(child).path)
            }
            #expect(!fm.fileExists(atPath: home.appendingPathComponent("auth.json").path))
        }
        let old = root.appendingPathComponent("existing")
        let sessions = old.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        PlanAccounts.linkCodexHistory(home: old, store: store)
        #expect(sessions.resolvingSymlinksInPath().path == sessions.path)
    }

    @Test(arguments: ["codex", "claude"])
    func aLateFailureCannotSignOutARenewedAccount(_ cli: String) async throws {
        let fixture = IsolatedProviderConsent(cli)
        defer { fixture.close() }
        let name = "ProviderStartupTests." + UUID().uuidString
        let settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let plans = PlanAccounts(settings: settings, consent: fixture.consent)
        let current = plans.acceptSignIn(PlanAccount(id: cli + ".login", cli: cli, home: "/tmp/renewed", email: "renewed@example.test"), replacing: cli)
        let key = cli == "codex" ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
        #expect(!plans.lostSignIn(cli, cli: cli, environment: [key: "/tmp/previous"]))
        let permit = try #require(fixture.consent.permit(cli))
        await plans.remember(current, binary: "/usr/bin/false-missing", base: [:], permit: permit)
        #expect(!plans.lost.contains(cli))
        #expect(!plans.signedOut.contains(cli))
        #expect(plans.lostSignIn(cli, cli: cli, environment: [key: "/tmp/renewed"]))
        #expect(plans.signedOut.contains(cli))
    }
}
