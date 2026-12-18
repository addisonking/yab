import Foundation
import Darwin
import Testing
@testable import Fast

@Suite(.serialized)
@MainActor
struct GeminiACPTests {
    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gemini acp " + UUID().uuidString)
        let consent = IsolatedProviderConsent("gemini")
        let client = GeminiACP()
        var binary: URL { root.appendingPathComponent("agy") }
        var page: URL { root.appendingPathComponent("page") }
        init(_ mode: String) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("evals/gemini-acp/fake_agy.py")
            try FileManager.default.copyItem(at: source, to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            try mode.write(to: root.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
            let browser = root.appendingPathComponent("browser")
            try GeminiLogin.browserScript.write(to: browser, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: browser.path)
        }
        func start(switching: Bool = false, limit: TimeInterval = 3) throws {
            try client.start(binary: binary.path, environment: ["PATH": "/usr/bin:/bin", "HOME": root.path,
                "BROWSER": root.appendingPathComponent("browser").path, "YAB_GEMINI_PAGE": page.path],
                cwd: root, page: page, switching: switching, permit: try #require(consent.consent.permit("gemini")), openingLimit: limit)
        }
        func close() {
            client.stop(); consent.close()
            if let text = try? String(contentsOf: root.appendingPathComponent("child-pid"), encoding: .utf8),
               let pid = Int32(text), pid > 1 { kill(pid, SIGTERM) }
            try? FileManager.default.removeItem(at: root)
        }
        var calls: [[String: Any]] {
            let text = (try? String(contentsOf: root.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        var methods: [String] { calls.compactMap { $0["method"] as? String } }
        func diagnostic(_ account: GeminiAccount? = nil) -> Comment {
            var state: [String: Any] = [
                "acpState": String(describing: client.state),
                "stderr": GeminiACP.redacted(client.stderr),
                "argv": calls.compactMap { $0["argv"] as? [String] },
                "methods": methods,
                "completed": FileManager.default.fileExists(atPath: root.appendingPathComponent("completed").path),
                "checking": FileManager.default.fileExists(atPath: root.appendingPathComponent("checking").path),
                "checked": FileManager.default.fileExists(atPath: root.appendingPathComponent("checked").path),
                "identityPrompt": FileManager.default.fileExists(atPath: root.appendingPathComponent("identity-prompt").path),
                "phases": (try? String(contentsOf: root.appendingPathComponent("phases.jsonl"), encoding: .utf8)) ?? ""
            ]
            if let account {
                state["ready"] = account.ready
                state["waiting"] = String(describing: account.waiting)
                state["trouble"] = account.trouble.map(GeminiACP.redacted) ?? ""
            }
            let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
            return Comment(rawValue: data.map { String(decoding: $0, as: UTF8.self) } ?? "Fixture diagnostics unavailable")
        }
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    @Test func launcherURLAndPendingConsentNeverCountAsSuccess() async throws {
        let fixture = try Fixture("pending"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        #expect(fixture.client.state == .authenticating)
        #expect(fixture.methods == ["initialize", "authenticate"])
        let request = try #require(fixture.calls.first { $0["method"] as? String == "initialize" })
        let params = try #require(request["params"] as? [String: Any])
        #expect(params["protocolVersion"] as? Int == 1)
        let capabilities = try #require(params["clientCapabilities"] as? [String: Any])
        #expect((capabilities["fs"] as? [String: Bool]) == ["readTextFile": false, "writeTextFile": false])
        #expect(fixture.client.url?.query?.contains("state=fixture%2Bstate") == true)
    }

    @Test(arguments: ["success", "success-exit", "fragmented", "server-request"])
    func successRequiresTheMatchingAuthenticateReply(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.client.url != nil)
        // Exit may arrive after the complete response; it cannot reverse it.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.client.state == .authenticated)
    }

    @Test func anUnrelatedRPCReplyCannotCompleteAuthentication() async throws {
        let fixture = try Fixture("misleading-success"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.client.state == .authenticating)
    }

    @Test func aSuccessfulExistingLoginNeedsNoBrowserChallenge() async throws {
        let fixture = try Fixture("already-signed-in"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.client.url == nil)
    }

    @Test func switchLogsOutBeforeAuthenticatingAndDoesNotUseTheTUI() async throws {
        let fixture = try Fixture("success"); defer { fixture.close() }
        try Data().write(to: fixture.root.appendingPathComponent("completed"))
        try fixture.start(switching: true)
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.methods == ["initialize", "logout", "authenticate"])
        #expect(fixture.calls.compactMap { $0["argv"] as? [String] } == [["acp"]])
    }

    @Test(arguments: ["error", "logout-error", "early-exit", "exit-with-child", "no-url", "long-diagnostic", "no-logout"])
    func failureEndsTheWaitWithoutFallingBack(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        // Only no-url tests the opening timeout. The other modes must reach
        // their protocol response, with ACP's production 15-second opening
        // budget rather than racing Python startup against 0.8 seconds.
        // The outer until() remains bounded to five seconds in every case.
        try fixture.start(switching: ["logout-error", "no-logout"].contains(mode), limit: mode == "no-url" ? 0.8 : 15)
        #expect(await until { if case .failed = fixture.client.state { return true }; return false }, fixture.diagnostic())
        if case .failed(let message) = fixture.client.state { #expect(message.lowercased().contains("try again.")) }
        if ["logout-error", "no-logout"].contains(mode) { #expect(!fixture.methods.contains("authenticate")) }
        #expect(fixture.client.state != .unsupported)
        #expect(fixture.calls.compactMap { $0["argv"] as? [String] } == [["acp"]], fixture.diagnostic())
        #expect(FeedbackDiagnostics.shared.events().contains { $0.kind == .geminiRequestFailed && $0.reason?.hasPrefix("signin.") == true })
        if mode == "error" {
            #expect(fixture.methods == ["initialize", "authenticate"], fixture.diagnostic())
            #expect(fixture.client.stderr.contains("Authentication refused"), fixture.diagnostic())
        }
        if mode == "logout-error" {
            #expect(fixture.methods == ["initialize", "logout"], fixture.diagnostic())
            #expect(fixture.client.stderr.contains("Logout refused"), fixture.diagnostic())
        }
        if mode == "long-diagnostic" { #expect(!fixture.client.stderr.contains("SENSITIVE_LONG_TOKEN")) }
    }

    @Test(arguments: ["unsupported", "initialize-error", "initialize-null", "initialize-no-newline"])
    func onlyInitializeFailureAllowsOldCLIFallback(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .unsupported })
        #expect(!fixture.methods.contains("authenticate"))
    }

    @Test func cancelIgnoresTheLateCallback() async throws {
        let fixture = try Fixture("controlled"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        fixture.client.stop()
        try Data().write(to: fixture.root.appendingPathComponent("complete"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.client.state == .stopped)
    }

    @Test func confirmationReportsThisProbeRatherThanCachedReadiness() async throws {
        let fixture = try Fixture("success"); defer { fixture.close() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Library/Keychains"), withIntermediateDirectories: true)
        let account = GeminiAccount(binary: fixture.binary.path)
        // The sign-in under test, not the host's login shell: Shell.find runs
        // `zsh -ilc` first, seconds on a loaded worker, inside these waits.
        let found = Shell.Found(gemini: fixture.binary.path, env: ProcessInfo.processInfo.environment)
        account.discovery = { _ in found }
        account.pretend(binary: fixture.binary.path, signedIn: true, models: "gemini-fixture Gemini Fixture")
        var proof: Bool?
        let find: (Bool) async -> Shell.Found = { _ in
            Shell.Found(gemini: fixture.binary.path, env: ["HOME": fixture.root.path, "PATH": "/usr/bin:/bin"])
        }
        let permit = try #require(fixture.consent.consent.permit("gemini"))
        await account.look(fresh: true, permit: permit, find: find, profile: fixture.root.appendingPathComponent("Yab Gemini"),
                           confirmed: { proof = $0 })
        #expect(proof == false && !account.ready)
        try Data().write(to: fixture.root.appendingPathComponent("completed"))
        await account.look(fresh: true, permit: permit, find: find, profile: fixture.root.appendingPathComponent("Yab Gemini"),
                           confirmed: { proof = $0 })
        #expect(proof == true && account.ready)
    }

    // Exercise the real account sign-in with only the provider process replaced.
    // No Google page, credentials or keychain response participates in this test.
    private func signingIn(_ mode: String, check: (Fixture, GeminiAccount) async throws -> Void) async throws {
        let fixture = try Fixture(mode)
        let previous = getenv("YAB_AGENT_GEMINI").map { String(cString: $0) }
        let cached = Shell.cached
        let account = GeminiAccount(binary: fixture.binary.path)
        defer {
            account.cancel()
            fixture.close()
            if let previous { setenv("YAB_AGENT_GEMINI", previous, 1) }
            else { unsetenv("YAB_AGENT_GEMINI") }
            Shell.cached = cached
        }
        try #require(setenv("YAB_AGENT_GEMINI", fixture.binary.path, 1) == 0)
        account.choice = GeminiChoice(source: .space(UUID()), email: "chosen@example.com")
        account.signIn(permit: try #require(fixture.consent.consent.permit("gemini")),
                       profile: fixture.root.appendingPathComponent("Yab Gemini"))
        try await check(fixture, account)
    }

    @Test func authenticatedBackendDoesNotWaitForTheOptionalIdentityTUI() async throws {
        try await signingIn("identity-prompt") { fixture, account in
            #expect(await until { account.ready && account.waiting == nil }, fixture.diagnostic(account))
            #expect(account.trouble == nil)
            #expect(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("identity-prompt").path) })
            #expect(account.identity == nil)
            #expect(account.notice == nil)
            // Sign-in is these three; since #1160 a second session may follow
            // to read the model list, and it never authenticates again.
            #expect(Array(fixture.methods.prefix(3)) == ["initialize", "logout", "authenticate"])
            #expect(fixture.methods.dropFirst(3).allSatisfy { ["initialize", "session/new"].contains($0) })
            #expect(fixture.calls.filter { ($0["argv"] as? [String])?.contains("/usage") == true }.count == 1)
        }
    }

    @Test func successfulACPStillRequiresTheCurrentBackendCheck() async throws {
        try await signingIn("identity-prompt-refused") { fixture, account in
            #expect(await until { account.waiting == nil }, fixture.diagnostic(account))
            #expect(!account.ready)
            #expect(account.trouble == "Antigravity couldn't verify Google's sign-in. Try again.", fixture.diagnostic(account))
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("identity-prompt").path))
        }
    }

    @Test func canceledBackendCheckCannotFinishSignInLater() async throws {
        try await signingIn("identity-prompt-cancel") { fixture, account in
            try #require(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("checking").path) }, fixture.diagnostic(account))
            account.cancel()
            try Data().write(to: fixture.root.appendingPathComponent("check-release"))
            #expect(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("checked").path) })
            try? await Task.sleep(for: .milliseconds(250))
            #expect(!account.ready && account.waiting == nil && account.identity == nil)
            #expect(account.trouble?.contains("canceled") == true)
        }
    }

    @Test func feedbackIncludesOnlyRecentRedactedSignInLogsAndHonorsItsToggle() throws {
        let log = GeminiSignInLog.shared
        log.begin()
        defer { log.begin() }
        log.append("keychain locked name@example.com https://accounts.google.com/auth?code=private access_token=secret")
        let site = try #require(URL(string: "https://example.test"))
        var draft = FeedbackSheet.Draft()
        draft.message = "Cannot connect Gemini"
        let request = FeedbackSheet.request(draft, site: site, diagnostics: "{}")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("gemini-signin-diagnostics.txt") && body.contains("keychain locked"))
        #expect(!body.contains("secret") && !body.contains("example.com") && !body.contains("code=private"))
        draft.includeDiagnostics = false
        let without = String(decoding: try #require(FeedbackSheet.request(draft, site: site, diagnostics: "{}").httpBody), as: UTF8.self)
        #expect(!without.contains("keychain locked") && !without.contains("gemini-signin-diagnostics.txt"))
        var now = Date()
        let expiring = GeminiSignInLog(clock: { now })
        expiring.append("failure")
        #expect(expiring.recent != nil)
        now = now.addingTimeInterval(301)
        #expect(expiring.recent == nil)
    }

    @Test func diagnosticsOmitOAuthSecretsAndEmailAddresses() {
        let text = GeminiACP.redacted("keychain error for name@example.com https://accounts.google.com/auth?state=secret access_token=secret bearer hidden")
        #expect(text.contains("keychain error"))
        #expect(!text.contains("secret") && !text.contains("example.com") && !text.contains("hidden"))
    }
}
