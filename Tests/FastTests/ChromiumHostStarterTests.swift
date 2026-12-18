import Foundation
import Darwin
import Testing
@testable import Fast

/// 1Password's host on Chromium tabs is the browser's child, not the door's
/// (ChromiumHostStarter): here this test process is both the browser and
/// the door, so the host's parent must be this process and the bytes and
/// the host's end must go as they do through the door's own child.
@Suite(.serialized)
struct ChromiumHostStarterTests {
    let origin = "chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/"

    private func world(_ script: String) throws -> (root: URL, manifest: URL, host: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let host = root.appendingPathComponent("host")
        try script.write(to: host, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: host.path)
        let manifest = root.appendingPathComponent("com.1password.1password.json")
        try JSONSerialization.data(withJSONObject: ["name": "com.1password.1password", "description": "Test",
            "path": host.path, "type": "stdio", "allowed_origins": [origin]]).write(to: manifest)
        return (root, manifest, host)
    }

    private func browser() throws -> ChromiumHostStarter.Server {
        let path = try #require(ChromiumHostStarter.socketPath(owner: getpid()))
        return try ChromiumHostStarter.Server(path: path, admit: { $0 == getpid() },
                                              program: { try ChromiumHostStarter.onePasswordProgram(manifest: $0, origin: $1) })
    }

    @Test func theBrowserStartsTheHostAndBytesPassBothWays() throws {
        let (root, manifest, host) = try world("#!/bin/sh\necho $PPID > \"$(dirname \"$0\")/parent\"\nexec /bin/cat\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try browser()
        defer { server.endAll() }
        var chromium: [Int32] = [-1, -1], back: [Int32] = [-1, -1]
        #expect(pipe(&chromium) == 0 && pipe(&back) == 0)
        (chromium + back).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        let output = FileHandle(fileDescriptor: back[1], closeOnDealloc: false)
        let input = chromium[0], origin = self.origin
        let asked = StartedBox()
        let done = DispatchSemaphore(value: 0)
        let status = CodeBox()
        Thread.detachNewThread {
            status.set(try? ChromiumNativeHostLauncher.serve(host: host, origin: origin, watched: true,
                input: input, output: output, error: .nullDevice) { i, o, e in
                let pid = ChromiumHostStarter.ask(owner: getpid(), manifest: manifest, origin: origin, ends: [i, o, e])
                asked.set(pid)
                return .elsewhere(pid ?? 0)
            })
            done.signal()
        }
        let frame = Data([5, 0, 0, 0]) + Data("{\"a\"}".utf8)
        _ = frame.withUnsafeBytes { write(chromium[1], $0.baseAddress, $0.count) }
        var echoed = [UInt8](repeating: 0, count: frame.count)
        var got = 0
        while got < frame.count {
            let n = echoed.withUnsafeMutableBytes { read(back[0], $0.baseAddress! + got, frame.count - got) }
            guard n > 0 else { break }
            got += n
        }
        #expect(Data(echoed) == frame)
        let pid = try #require(asked.get())
        #expect(server.running.contains(pid))
        let parent = try String(contentsOf: root.appendingPathComponent("parent"), encoding: .utf8)
        #expect(parent.trimmingCharacters(in: .whitespacesAndNewlines) == String(getpid()))
        close(chromium[1])
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(status.get() == 0)
        [chromium[0], back[0], back[1]].forEach { close($0) }
        let deadline = Date().addingTimeInterval(3)
        while server.running.contains(pid), Date() < deadline { usleep(20_000) }
        #expect(!server.running.contains(pid))
    }

    @Test func aHostThatStaysAfterEOFIsEndedByPid() throws {
        let (root, manifest, host) = try world("#!/bin/sh\ncat > /dev/null\nexec /bin/sleep 30\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try browser()
        defer { server.endAll() }
        var chromium: [Int32] = [-1, -1]
        #expect(pipe(&chromium) == 0)
        chromium.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        let input = chromium[0], origin = self.origin
        let asked = StartedBox()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = try? ChromiumNativeHostLauncher.serve(host: host, origin: origin, watched: true,
                input: input, output: .nullDevice, error: .nullDevice) { i, o, e in
                let pid = ChromiumHostStarter.ask(owner: getpid(), manifest: manifest, origin: origin, ends: [i, o, e])
                asked.set(pid)
                return .elsewhere(pid ?? 0)
            }
            done.signal()
        }
        let deadline = Date().addingTimeInterval(5)
        while asked.get() == nil, Date() < deadline { usleep(20_000) }
        let pid = try #require(asked.get())
        let started = Date()
        close(chromium[1])
        #expect(done.wait(timeout: .now() + 5) == .success)
        close(chromium[0])
        #expect(Date().timeIntervalSince(started) < 4)
        let gone = Date().addingTimeInterval(3)
        while server.running.contains(pid), Date() < gone { usleep(20_000) }
        #expect(!server.running.contains(pid))
    }

    @Test func aStrangerIsNotServed() throws {
        let (root, manifest, _) = try world("#!/bin/sh\nexec /bin/cat\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try #require(ChromiumHostStarter.socketPath(owner: getpid()))
        let server = try ChromiumHostStarter.Server(path: path, admit: { _ in false },
                                                    program: { try ChromiumHostStarter.onePasswordProgram(manifest: $0, origin: $1) })
        defer { server.endAll() }
        let null = FileHandle(forUpdatingAtPath: "/dev/null")!
        #expect(ChromiumHostStarter.ask(owner: getpid(), manifest: manifest, origin: origin, ends: [null, null, null]) == nil)
        #expect(server.running.isEmpty)
    }

    @Test func onlyOnePasswordsHostIsStartedByTheBrowser() throws {
        let (root, manifest, _) = try world("#!/bin/sh\nexec /bin/cat\n")
        defer { try? FileManager.default.removeItem(at: root) }
        var apple = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! [String: Any]
        apple["name"] = "com.apple.passwordmanager"
        try JSONSerialization.data(withJSONObject: apple).write(to: manifest)
        #expect(throws: (any Error).self) { try ChromiumHostStarter.onePasswordProgram(manifest: manifest, origin: origin) }
    }
}

private final class StartedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?
    func set(_ new: Int32?) { lock.withLock { value = new } }
    func get() -> Int32? { lock.withLock { value } }
}

private final class CodeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?
    func set(_ new: Int32?) { lock.withLock { value = new } }
    func get() -> Int32? { lock.withLock { value } }
}
