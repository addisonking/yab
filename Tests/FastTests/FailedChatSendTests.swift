import Foundation
import Testing
@testable import Fast

/// Codex's initialize reply and item echoes are local fixtures. No process,
/// account, provider connection or permissions are needed.
@MainActor @Suite(.serialized)
struct FailedChatSendTests {
    private let timeout = "Connection timed out during initialization"

    private func chat(_ words: String) -> (Agents, Agents.Session) {
        let agents = Agents()
        let session = Agents.Session(id: UUID().uuidString, cli: "codex", name: "ChatGPT",
                                     prompt: "Private launch instructions", state: .starting)
        session.title = "Short title"
        session.origin = .newTabs
        session.saying = [words]
        session.asked = [words]
        session.full = false
        agents.register(session)
        return (agents, session)
    }

    @Test(arguments: [false, true])
    func initializationFailureKeepsSubmittedWordsAndTheErrorOnDisk(textOnly: Bool) throws {
        let words = "Please keep all of these words, including the second line.\nEven before the first echo."
        let (agents, session) = chat(words)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(session.id)
        defer {
            Chats.shared.remove(session.id)
            try? FileManager.default.removeItem(at: folder)
        }
        session.textOnly = textOnly
        session.carrying = [["f:note.txt"]]
        let file = folder.appendingPathComponent("note.txt")
        session.attaching = [[.file(file)]]
        var requestID: Int?
        let server = CodexServer { data in
            let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            requestID = request?["id"] as? Int
        }
        server.open(thread: nil, fork: nil, instructions: "", cwd: folder.path)
        server.say(session.prompt)
        #expect(session.items.isEmpty && session.sends == 1)
        let id = try #require(requestID)
        agents.hear(server.heard(["id": id, "error": ["message": timeout]]), on: session)
        #expect(session.state == .failed && session.sends == 1)
        #expect(session.saying.isEmpty && session.attaching.isEmpty && session.carrying.isEmpty)
        #expect(session.textOnly == textOnly && !session.full && session.process == nil)
        let kept = try #require(Chats.shared.chat(session.id))
        Chats.write([kept], to: folder)
        let restored = try #require(Chats.read(folder).first)
        #expect(restored.state == "failed" && restored.answer == timeout)
        #expect(restored.preview == "The connection dropped partway.")
        #expect(restored.title == "Short title")
        Chats.shared.keep(restored)
        let revived = try #require(Agents().revive(restored.id))
        #expect(!revived.full && revived.textOnly == textOnly && revived.sent.isEmpty)
        let turns = ChatTranscript.turns(for: restored, live: false)
        try #require(turns.count == 1 && turns[0].count == 1)
        let item = turns[0][0]
        #expect(item.kind == .asked && item.text == words && item.detail == "f:note.txt")
        #expect(ChatTranscript.retryable(item, sent: [.file(file)])?.id == item.id)
        #expect(ChatTranscript.retryable(item, sent: []) == nil)
        let plain = ChatItem(id: "plain", kind: .asked, text: words, state: .done)
        #expect(ChatTranscript.retryable(plain, sent: [])?.text == words)
        #expect(session.sent[item.id] == [.file(file)])
        #expect(!restored.items.contains { $0.text.contains(session.prompt) || $0.detail.contains(file.path) })
    }

    @Test func failedFollowUpLeavesTheEarlierTurnAndQueuedMessageAlone() throws {
        let (agents, session) = chat("My follow-up")
        defer { Chats.shared.remove(session.id) }
        session.items = [ChatItem(id: "first", kind: .asked, text: "First question", state: .done),
                         ChatItem(id: "answer", kind: .message, text: "Earlier answer", state: .done)]
        session.saying.append("Wait for later")
        session.queue = ["Wrapped queue entry"]
        session.carrying = [[], ["f:queued.txt"]]
        session.attaching = [[], [.quote("later")]]
        session.result = timeout
        agents.finish(session, .failed)
        let late = ChatItem(id: "late", kind: .asked, text: session.prompt, state: .done)
        agents.hear([.started(late, raw: [:]), .completed(late)], on: session)
        let kept = try #require(Chats.shared.chat(session.id))
        #expect(kept.turns.compactMap { $0.first?.text } == ["First question", "My follow-up"])
        #expect(session.items == kept.items && session.sends == 1)
        #expect(session.queue.count == 1 && session.saying == ["Wait for later"])
        #expect(session.carrying == [["f:queued.txt"]] && session.attaching == [[.quote("later")]])
    }

    @Test(arguments: [true, false])
    func retryAndQueuedMessageKeepTheirOwnWordsAndAttachments(task: Bool) throws {
        let (agents, session) = chat("Retry this")
        defer {
            session.turnPermit.revoke()
            session.state = .done
            Chats.shared.remove(session.id)
        }
        let originalLabels = ChatAttachment.labels(tabs: [], files: [], quotes: ["original"])
        let queuedLabels = ChatAttachment.labels(tabs: [], files: [], quotes: ["queued"])
        session.carrying = [originalLabels]
        session.attaching = [[.quote("original")]]
        agents.followUp(session.id, "Take back", with: [.quote("removed")], queue: true)
        agents.followUp(session.id, "Do later", with: [.quote("queued")], queue: true)
        session.result = timeout
        agents.finish(session, .failed)
        let failed = try #require(session.items.first { $0.kind == .asked })
        let sent = try #require(session.sent[failed.id])
        #expect(failed.text == "Retry this" && sent == [.quote("original")])
        agents.unqueue(session.id, at: 0)
        #expect(session.saying == ["Do later"] && session.carrying == [queuedLabels])
        #expect(session.attaching == [[.quote("queued")]])

        // The same follow-up as Try Again. Revoke before yielding the main
        // actor, then feed both Codex echoes locally without a provider.
        session.task = task
        agents.followUp(session.id, failed.text, with: sent)
        session.turnPermit.revoke()
        session.state = .running
        #expect(session.saying == ["Retry this", "Do later"] && session.sends == 2)
        let echo = ChatItem(id: "retry", kind: .asked, text: "wrapped retry", state: .done)
        agents.hear([.started(echo, raw: [:]), .completed(echo)], on: session)
        let retry = try #require(session.items.first { $0.id == echo.id })
        #expect(retry.text == failed.text && retry.detail == failed.detail && session.sent[retry.id] == sent)
        try #require(session.queue.count == 1 && session.saying == ["Do later"])
        let queued = ChatItem(id: "queued", kind: .asked, text: session.queue.removeFirst(), state: .done)
        agents.hear([.completed(queued)], on: session)
        let last = try #require(session.items.first { $0.id == queued.id })
        #expect(last.text == "Do later" && last.detail == queuedLabels.joined(separator: "\n"))
        #expect(session.sent[last.id] == [.quote("queued")])
        #expect(session.saying.isEmpty && session.carrying.isEmpty && session.attaching.isEmpty)
    }

    @Test(arguments: [true, false])
    func failureAfterEchoDoesNotDuplicateOrRevealThePrompt(withStart: Bool) {
        let (agents, session) = chat("Already shown")
        defer { Chats.shared.remove(session.id) }
        let item = ChatItem(id: "echo", kind: .asked, text: session.prompt, state: .done)
        if withStart { agents.hear([.started(item, raw: [:])], on: session) }
        agents.hear([.completed(item), .failed(timeout, fatal: true)], on: session)
        #expect(session.saying.isEmpty && session.items.map(\.text) == ["Already shown"])
        #expect(session.items.first?.id == "echo")
    }

    @Test func aSteerSentBeforeInitializationStaysInTheSameTurn() throws {
        let (agents, session) = chat("First message")
        defer { Chats.shared.remove(session.id) }
        session.saying.append("One more thing")
        session.steering = 1
        agents.hear([.failed(timeout, fatal: true)], on: session)
        let saved = try #require(Chats.shared.chat(session.id))
        #expect(saved.turns.count == 1 && saved.items.map(\.text) == ["First message", "One more thing"])
        #expect(saved.items.map(\.name) == ["", "steer"])
        #expect(session.sends == 2 && session.steering == 0)
    }

    @Test func quietWorkDoesNotBecomeAUserMessage() {
        let (agents, session) = chat("Internal task")
        session.quiet = true
        session.memoryOnly = true
        agents.finish(session, .failed)
        #expect(session.items.isEmpty && Chats.shared.chat(session.id) == nil)
    }

    @Test func aSavedChatRemembersItsHistoryStoreWithoutAnAccountPath() throws {
        let (agents, session) = chat("Keep the thread")
        defer { Chats.shared.remove(session.id) }
        session.thread = UUID().uuidString
        session.codexInYab = true
        session.env = ["CODEX_HOME": "/tmp/private-test-account"]
        session.result = timeout
        agents.finish(session, .failed)
        let saved = try #require(Chats.shared.chat(session.id))
        let data = try JSONEncoder().encode(saved)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-test-account"))
        let restored = try JSONDecoder().decode(Chat.self, from: data)
        #expect(restored.codexInYab == true && restored.thread == session.thread)
        let revived = try #require(Agents().revive(session.id))
        #expect(revived.codexInYab && revived.thread == session.thread)
    }

    @Test func legacyFailureHasAnErrorRowButNoFabricatedQuestionOrRetry() {
        var saved = Chat(id: "legacy", title: "Renamed by the user", began: .newTabs, cli: "codex",
                         items: [], state: "failed", answer: timeout, started: Date(), updated: Date())
        let displayed = ChatTranscript.turns(for: saved, live: false)
        #expect(displayed.count == 1 && displayed.first?.isEmpty == true)
        #expect(saved.turns.isEmpty && ChatTranscript.turns(for: saved, live: true).isEmpty)
        saved.state = "done"
        #expect(ChatTranscript.turns(for: saved, live: false).isEmpty)
    }
}
