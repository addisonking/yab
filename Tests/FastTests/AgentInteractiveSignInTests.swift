import Foundation
import SyncKit
import Testing
@testable import Fast

@MainActor
struct AgentInteractiveSignInTests {
    private func task(_ cli: String = "claude", remote: RemoteTaskOrigin? = nil) -> Agents.Session {
        Agents.Session(id: remote?.mapping.session ?? UUID().uuidString, cli: cli, name: "Task",
                       prompt: "Read this page", state: .starting, remoteTask: remote)
    }

    private func mayPrompt(_ session: Agents.Session, hidden: Bool = false, nobody: Bool = false) -> Bool {
        Agents.mayPromptForSignIn(session, hidden: hidden, nobody: nobody)
    }

    @Test func aPersonCanStillSignInFromAChatTaskOrInteractiveTerminal() {
        for cli in ["claude", "codex", "cursor"] {
            let session = task(cli)
            #expect(mayPrompt(session))
            session.task = true
            #expect(mayPrompt(session))
            session.state = .signingIn
            #expect(mayPrompt(session))
            #expect(!mayPrompt(session, hidden: true))
            session.person = "tty"
            #expect(mayPrompt(session, hidden: true))
            #expect(!mayPrompt(session, nobody: true))
        }
    }

    @Test func pageIdeasAndWatchRepairsCannotOpenLoginInAVisibleWindow() {
        for name in ["Ideas", "Watch: fixture"] {
            let session = task()
            session.name = name
            session.textOnly = name == "Ideas"
            session.quiet = true
            #expect(!session.sealed && !session.providerBackground)
            #expect(!mayPrompt(session))
        }
    }

    @Test func eachUnattendedOriginOnItsOwnSuppressesLogin() {
        let automatic: [(Agents.Session) -> Void] = [
            { $0.sealed = true }, { $0.providerBackground = true }, { $0.parent = "parent" },
            { $0.assistant = "assistant" }, { $0.routine = "daily" }, { $0.fromPhone = true },
            { $0.knowing = true }, { $0.remembering = true }, { $0.memoryOnly = true },
            { $0.person = "caller" }, { $0.person = "none" },
            { $0.backgroundPermit = BackgroundPermit(mail: false, epoch: "test", settings: .standard) },
        ]
        for configure in automatic {
            let session = task()
            configure(session)
            #expect(!mayPrompt(session))
        }
        #expect(!mayPrompt(task(), nobody: true))
    }

    @Test func immutablePhoneOriginBlocksLoginEvenWithoutTheTransientFlag() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "request": UUID().uuidString.lowercased(),
            "digest": String(repeating: "a", count: 64), "session": UUID().uuidString.lowercased(),
            "account": "fixture", "phone": "phone", "mac": "mac", "space": "fixture",
            "cli": "claude", "policy": "read-only/v1", "attempted": true,
        ] as [String: Any])
        let origin = try RemoteTaskOrigin(JSONDecoder().decode(TaskLaunch.Mapping.self, from: data))
        let session = task(remote: origin)
        #expect(!session.fromPhone)
        #expect(!mayPrompt(session))
    }
}
