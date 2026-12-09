import Darwin
import Foundation
import Testing
@testable import Fast
@testable import YabUpdate

struct CortexBehaviorTests {
    @Test func disabledHistoriesDoNotEvenDiscoverBrowsers() {
        for ownOnly in [false, true] {
            let sources = OtherHistory.sources(choices: ["Chrome": false], ownOnly: ownOnly) {
                Issue.record("Browser discovery ran without a history opt-in")
                return []
            }
            #expect(sources.isEmpty)
        }
        #expect(OtherHistory.sources(choices: ["Chrome": true], ownOnly: true) {
            Issue.record("Own-only world inspected another browser")
            return []
        }.isEmpty)
    }

    @Test func historyOptInSelectsOnlyTheNamedSource() {
        let chrome = Chromium.known.first { $0.name == "Chrome" }!
        let arc = Chromium.known.first { $0.name == "Arc" }!
        var discoveries = 0
        let sources = OtherHistory.sources(choices: ["Chrome": true], ownOnly: false) {
            discoveries += 1
            return [arc, chrome]
        }
        #expect(discoveries == 1)
        #expect(sources == [chrome])
        #expect(!sources[0].credentialAccess)
    }

    @Test func browserDiscoveryDoesNotRequireInspectingAProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cortex-discovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Even an empty container is offered without looking for profile
        // markers. Its contents are inspected only by the chosen operation.
        let source = Chromium.Source(name: "Fixture", folder: "Fixture", service: "Fixture Safe Storage",
                                     account: "Fixture", bundle: "dev.yab.tests.absent-browser", dataRoot: root)
        #expect(Chromium.installed(among: [source]) == [source])
    }

    @MainActor @Test func passiveAgentDiscoveryDoesNotRunLoginScripts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cortex-shell-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = root.appendingPathComponent("login-shell")
        let marker = root.appendingPathComponent("executed")
        try "#!/bin/sh\n/usr/bin/touch \"$MARKER\"\nprintf '__yab_agent__\\n/usr/bin:/bin\\n__yab_token__\\nfixture-token\\n__yab_token__\\n'\n"
            .write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        let env = ["HOME": root.path, "SHELL": shell.path, "PATH": "/usr/bin:/bin", "MARKER": marker.path]
        let passive = await Shell.discover(environment: env, resolvingLogin: false)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(!passive.late)
        let active = await Shell.discover(environment: env, resolvingLogin: true)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(active.env[Shell.claudeToken] == "fixture-token")
    }

    @Test func restartCannotRunAnArbitraryCommandOrTarget() throws {
        let request = try #require(Relaunch.Request(arguments: [Relaunch.flag, "42", "--background"]))
        #expect(request.pid == 42 && request.behind)
        for args in [[], [Relaunch.flag], [Relaunch.flag, "0"], [Relaunch.flag, "-1"],
                     [Relaunch.flag, "42", "/tmp/fake.app"], [Relaunch.flag, "42", "-c", "echo nope"]] {
            #expect(Relaunch.Request(arguments: args) == nil)
        }
        #expect(Relaunch.environment(["YAB_PROBE": "isolated", "YAB_HISTORY": "own", "DYLD_INSERT_LIBRARIES": "/tmp/injected.dylib",
                                     "ANTHROPIC_API_KEY": "fixture", "PATH": "/tmp"]) == ["YAB_PROBE": "isolated", "YAB_HISTORY": "own"])
    }

    /// The restart waits for whatever LaunchServices files under this bundle
    /// or the one a swap set aside (YabCore winding down, register 2596),
    /// never for a copy of Yab anywhere else.
    @Test func restartWaitsOnlyForThisBundleAndTheOneSetAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("relaunch-\(UUID().uuidString)")
        let here = folder.appendingPathComponent("yab.app"), aside = folder.appendingPathComponent("yab.app.old")
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: here)
        #expect(Relaunch.contains([here, aside], here))
        #expect(Relaunch.contains([here, aside], aside))
        #expect(Relaunch.contains([here, aside], link))
        #expect(Relaunch.contains([here, aside], URL(fileURLWithPath: here.path + "/")))
        #expect(!Relaunch.contains([here, aside], folder.appendingPathComponent("yab Dev.app")))
        #expect(!Relaunch.contains([here, aside], nil))
    }

    /// A pid already gone is exited at once; a running one is not, until it goes.
    @Test func restartSeesAnExitFromTheKernel() async throws {
        // This test exercises the kernel waiter, not Foundation's run-loop
        // bookkeeping. Own and reap a real child directly across the awaits.
        var child: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { for argument in arguments { free(argument) } }
        try #require(arguments[0] != nil && arguments[1] != nil)
        // /bin/sleep needs no inherited environment or shell setup.
        var sleepEnvironment: [UnsafeMutablePointer<CChar>?] = [nil]
        var inheritedMask = sigset_t()
        let maskRead = pthread_sigmask(SIG_BLOCK, nil, &inheritedMask)
        var inheritedDisposition = sigaction()
        let dispositionRead = sigaction(SIGTERM, nil, &inheritedDisposition)
        let handler = dispositionRead == 0
            ? unsafeBitCast(inheritedDisposition.__sigaction_u.__sa_handler, to: UInt.self) : UInt.max
        print("CORTEX_CHILD_SIGNALS blocked=\(maskRead == 0 ? sigismember(&inheritedMask, SIGTERM) : -1) handler=\(handler)")
        // Cooperative workers can inherit a signal mask or ignored signal.
        // Give this owned child the ordinary SIGTERM contract explicitly.
        var spawnAttributes: posix_spawnattr_t? = nil
        try #require(posix_spawnattr_init(&spawnAttributes) == 0)
        defer { posix_spawnattr_destroy(&spawnAttributes) }
        var childMask = sigset_t()
        var childDefaults = sigset_t()
        try #require(sigemptyset(&childMask) == 0)
        try #require(sigemptyset(&childDefaults) == 0)
        try #require(sigaddset(&childDefaults, SIGTERM) == 0)
        try #require(posix_spawnattr_setsigmask(&spawnAttributes, &childMask) == 0)
        try #require(posix_spawnattr_setsigdefault(&spawnAttributes, &childDefaults) == 0)
        try #require(posix_spawnattr_setflags(&spawnAttributes,
                                            Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)) == 0)
        let spawned = sleepEnvironment.withUnsafeMutableBufferPointer { envp in
            arguments.withUnsafeMutableBufferPointer { argv in
                posix_spawn(&child, "/bin/sleep", nil, &spawnAttributes, argv.baseAddress!, envp.baseAddress!)
            }
        }
        try #require(spawned == 0 && child > 1, "posix_spawn failed: \(spawned), pid: \(child)")
        var owned = true
        var status: Int32 = 0
        func reapOnce() throws -> Bool {
            let result = waitpid(child, &status, WNOHANG)
            if result == child { owned = false; return true }
            if result == 0 { return false }
            let code = errno
            if code == EINTR { return false }
            // Never signal a PID whose ownership has already been lost.
            if code == ECHILD { owned = false }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer {
            if owned {
                _ = kill(child, SIGKILL)
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(2))
                while owned && clock.now < deadline {
                    do { if try reapOnce() { break } }
                    catch { Issue.record("Cannot reap owned sleep fixture: \(error)"); break }
                    usleep(10_000)
                }
                if owned { Issue.record("Owned sleep fixture did not reap within its cleanup deadline") }
            }
        }
        #expect(!(await Relaunch.exited(child, by: Date().addingTimeInterval(0.3))))
        try #require(kill(child, SIGTERM) == 0)
        #expect(await Relaunch.exited(child, by: Date().addingTimeInterval(5)))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        var reaped = false
        repeat {
            reaped = try reapOnce()
            if reaped { break }
            try await Task.sleep(for: .milliseconds(10))
        } while clock.now < deadline
        try #require(reaped, "Owned child did not reap within five seconds")
        #expect(status & 0x7f == SIGTERM)
        #expect(await Relaunch.exited(child, by: Date().addingTimeInterval(1)))
    }
}
