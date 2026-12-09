import XCTest
import Foundation
import Darwin
@testable import YabCoreClient

/// A peer that reads and throws away everything, like a helper keeping up
/// with a screen share.
private final class Sink: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let queue = DispatchQueue(label: "YabCoreClientTests.sink")
    init() throws {
        path = "/tmp/yc-sink-\(UUID().uuidString).sock"
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        let descriptor = listener
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0, Darwin.listen(listener, 1) == 0 else { throw YabCoreError.transport("Sink bind failed") }
        queue.async { [self] in
            let peer = Darwin.accept(listener, nil, nil)
            guard peer >= 0 else { return }
            defer { Darwin.close(peer) }
            var buffer = [UInt8](repeating: 0, count: 262_144)
            while Darwin.read(peer, &buffer, buffer.count) > 0 {}
        }
    }
    deinit { Darwin.close(listener); unlink(path) }
}

final class SocketOutputDrainTests: XCTestCase {
    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    /// A screen share sends frames of a few hundred KB, 30 a second, for as
    /// long as it lasts. Written bytes must leave the output buffer's storage,
    /// not only its visible range: 0.50.2 kept every byte ever sent (#642).
    func testWrittenFramesLeaveTheOutputStorage() async throws {
        let sink = try Sink()
        let socket = try Socket(path: sink.path)
        socket.start()
        let frame = Data(repeating: 0x61, count: 300_000)
        let frames = 1_000 // 300 MB, about 33 seconds of sharing
        let before = footprint()
        for _ in 0 ..< frames {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                socket.send(frame) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }
        var left = 1
        for _ in 0 ..< 2_000 where left > 0 {
            let flow = await socket.flowSnapshot()
            left = (flow["output"] ?? 0) + (flow["parked"] ?? 0)
            if left > 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        XCTAssertEqual(left, 0, "The sink reads everything; the output must drain")
        let grown = footprint() - before
        print("SOCKET_OUTPUT_DRAIN sent_mb=\(frames * frame.count / 1_000_000) footprint_growth_mb=\(grown / 1_000_000)")
        XCTAssertLessThan(grown, 64 * 1024 * 1024, "Sent bytes stayed in the output buffer's storage")
        socket.close()
    }
}
