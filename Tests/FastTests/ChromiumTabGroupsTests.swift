import Foundation
import Testing
@testable import Fast

@MainActor
@Suite(.serialized)
struct ChromiumTabGroupsTests {
    private func turn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func waitForScans(_ count: Int, in groups: ChromiumTabGroups) async throws {
        // The queue callback starts Tasks; one dispatch turn does not finish publication.
        let reached = try await Loaded.until(4) { groups.scans == count }
        #expect(reached, "Expected \(count) completed group scans, got \(groups.scans)")
        // Let the task holding refreshing unwind before requesting the next scan.
        await turn()
    }

    @Test func changesWaitForConnectionAndCoalesceAfterSetters() async throws {
        let groups = ChromiumTabGroups()
        groups.changed()
        await turn()
        #expect(groups.scans == 0, "A WebKit-only launch has no grouping work")
        groups.start()
        for _ in 0..<100 { groups.changed() }
        #expect(groups.scans == 0, "A setter must finish before reading its state")
        try await waitForScans(1, in: groups)
        #expect(groups.scans == 1)
        groups.changed()
        try await waitForScans(2, in: groups)
        #expect(groups.scans == 2)
    }

    @Test func unchangedStateHasNoPeriodicScanAndReconnectInvalidates() async throws {
        let groups = ChromiumTabGroups()
        groups.start()
        try await waitForScans(1, in: groups)
        let before = groups.scans
        // More than two periods of the removed half-second timer.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(groups.scans == before)
        groups.start()
        try await waitForScans(before + 1, in: groups)
        #expect(groups.scans == before + 1, "A new helper must receive the groups again")
    }
}
