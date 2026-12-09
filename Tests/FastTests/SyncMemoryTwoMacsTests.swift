import Foundation
import Testing
import SyncKit
@testable import Fast

/// Agent memory between two Macs (register 3060, feedback 2243): a Mac that
/// never drew a page another Mac wrote must not remove it, its seeds must
/// not replace the other Mac's briefs, a page both changed keeps both, and
/// what was lost can come back from the journal.
@MainActor
struct SyncMemoryTwoMacsTests {
    init() { SyncShapes.register() }

    private func folder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(name)-\(UUID())")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("episodic"), withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, _ path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    /// What one Mac sends, taken by the other, as a delivery does.
    @discardableResult
    private func send(_ from: Journal, to: Journal) throws -> [Record] {
        let out = from.pending()
        try from.sent(out)
        return try to.receive(out.map { ($0.record, $0.version) })
    }

    /// A delivery drawn into the folder: each page as the records make it.
    private func draw(_ records: [Record], into folder: URL, journal: Journal) throws {
        let files = SyncShapes.memoryFiles(from: journal.living(SyncShapes.memory))
        for record in records {
            let path = record.fields["day"]?.string ?? record.id
            if let text = files[path] { try write(text, path, in: folder) }
            else { try? FileManager.default.removeItem(at: folder.appendingPathComponent(path)) }
        }
    }

    private func seeds(in folder: URL) throws {
        try write(Seeds.user, "USER.md", in: folder)
        try write(Seeds.operating, "MEMORY.md", in: folder)
        try write(Seeds.taxonomy, "TAXONOMY.md", in: folder)
    }

    private func alive(_ journal: Journal, _ id: String) -> String? {
        journal.record(.init(collection: SyncShapes.memory, id: id)).flatMap { $0.alive() ? $0["text"]?.string : nil }
    }

    /// The report: Mac A writes pages, Mac B (seeds only, holding A's pages
    /// back, here as Forget's review does) reads its folder and sends.
    /// Before, B's read removed every page of A's and put its seeds over
    /// A's briefs, all with stamps of now.
    @Test func aMacThatNeverDrewThePagesLeavesThem() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Basix\nRuns a studio in Lisbon.\n", "USER.md", in: a)
        try write("# Rules\nAnswer in short lines.\n", "MEMORY.md", in: a)
        try write("# Acme\nA client since 2024.\n", "companies/acme.md", in: a)
        try write("# 2026-11-10\n\n## 09:00 Restored memory\nThirteen pages.\n", "episodic/2026-11-10.md", in: a)
        try seeds(in: b)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(jb, in: b)
        try SyncShapes.reconcileMemory(ja, in: a)
        try send(ja, to: jb)
        // B's 30-second read, its folder as it was.
        try SyncShapes.reconcileMemory(jb, in: b)
        try SyncShapes.reconcileMemory(jb, in: b)
        try send(jb, to: ja)
        #expect(alive(ja, "companies/acme.md") == "# Acme\nA client since 2024.\n")
        #expect(alive(ja, "USER.md") == "# Basix\nRuns a studio in Lisbon.\n")
        #expect(alive(ja, "MEMORY.md") == "# Rules\nAnswer in short lines.\n")
        #expect(ja.living(SyncShapes.memory).contains { $0["day"]?.string == "episodic/2026-11-10.md" })
        #expect(!ja.all(SyncShapes.memory).contains { !$0.alive() })
    }

    /// The same two Macs as the old read had them: it removes A's page and
    /// puts B's seed over A's brief. Kept so the cause stays on record.
    @Test func theOldTwoWayReadRemovedThem() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Basix\nRuns a studio in Lisbon.\n", "USER.md", in: a)
        try write("# Acme\nA client since 2024.\n", "companies/acme.md", in: a)
        try seeds(in: b)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        try ja.reconcile(SyncShapes.memory, SyncShapes.memory(in: a))
        try send(ja, to: jb)
        try jb.reconcile(SyncShapes.memory, SyncShapes.memory(in: b))
        try send(jb, to: ja)
        #expect(alive(ja, "companies/acme.md") == nil)
        #expect(alive(ja, "USER.md") == Seeds.user)
    }

    /// B draws what comes and goes on: nothing is sent back, the briefs
    /// land in B's folder over its seeds.
    @Test func aDrawnDeliveryIsNoEdit() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Basix\nRuns a studio.\n", "USER.md", in: a)
        try write("# Acme\nA client.\n", "companies/acme.md", in: a)
        try seeds(in: b)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(ja, in: a)
        try SyncShapes.reconcileMemory(jb, in: b)
        try draw(try send(ja, to: jb), into: b, journal: jb)
        #expect(read("USER.md", in: b) == "# Basix\nRuns a studio.\n")
        try SyncShapes.reconcileMemory(jb, in: b)
        #expect(jb.pending().isEmpty)
    }

    /// An older Yab's seed over a brief this Mac holds is answered with the brief.
    @Test func aSeedFromElsewhereGetsTheBriefBack() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Basix\nRuns a studio.\n", "USER.md", in: a)
        try seeds(in: b)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(ja, in: a)
        try send(ja, to: jb)
        // The old read on B: its seed with a stamp of now.
        try jb.reconcile(SyncShapes.memory, SyncShapes.memory(in: b))
        try send(jb, to: ja)
        #expect(alive(ja, "USER.md") == Seeds.user)
        try SyncShapes.reconcileMemory(ja, in: a)
        #expect(alive(ja, "USER.md") == "# Basix\nRuns a studio.\n")
    }

    /// Both Macs changed a page since B last drew it: both are kept.
    @Test func aPageBothChangedKeepsBoth() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Acme\nv0\n", "companies/acme.md", in: a)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(ja, in: a)
        try SyncShapes.reconcileMemory(jb, in: b)
        try draw(try send(ja, to: jb), into: b, journal: jb)
        try SyncShapes.reconcileMemory(jb, in: b)
        try write("# Acme\nfrom A\n", "companies/acme.md", in: a)
        try SyncShapes.reconcileMemory(ja, in: a)
        try write("# Acme\nfrom B\n", "companies/acme.md", in: b)
        try send(ja, to: jb) // not drawn yet: B's folder holds its own edit
        let copies = try SyncShapes.reconcileMemory(jb, in: b)
        #expect(alive(jb, "companies/acme.md") == "# Acme\nfrom B\n")
        #expect(alive(jb, "companies/acme (other copy).md") == "# Acme\nfrom A\n")
        #expect(copies.map(\.id) == ["companies/acme (other copy).md"])
        // The copy, not in B's folder yet, stays until it is drawn.
        try SyncShapes.reconcileMemory(jb, in: b)
        #expect(alive(jb, "companies/acme (other copy).md") == "# Acme\nfrom A\n")
    }

    /// A page this Mac held and deleted still goes from every Mac.
    @Test func aPageDeletedHereIsRemoved() throws {
        let b = try folder("b")
        defer { try? FileManager.default.removeItem(at: b) }
        try write("# Acme\nA client.\n", "companies/acme.md", in: b)
        let jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(jb, in: b) // first read: nothing removed
        try SyncShapes.reconcileMemory(jb, in: b)
        try FileManager.default.removeItem(at: b.appendingPathComponent("companies/acme.md"))
        try SyncShapes.reconcileMemory(jb, in: b)
        #expect(jb.record(.init(collection: SyncShapes.memory, id: "companies/acme.md"))?.alive() == false)
    }

    /// A page that stops going up here (it grew past a record, or mail
    /// wrote into it) is no removal: the account keeps its last copy, for
    /// pages and for a diary day alike (#1040, r0c0y).
    @Test func aPageThatStopsGoingUpIsNoRemoval() throws {
        let b = try folder("b")
        defer { try? FileManager.default.removeItem(at: b) }
        try write("# Acme\nA client.\n", "companies/acme.md", in: b)
        try write("# Jane\nA friend.\n", "people/jane.md", in: b)
        try write("## 09:00 Morning\nCoffee.\n", "episodic/2026-11-21.md", in: b)
        let jb = try Journal(path: nil, device: "mac-b")
        try SyncShapes.reconcileMemory(jb, in: b) // first read: nothing removed
        try SyncShapes.reconcileMemory(jb, in: b)
        let entry = try #require(jb.all(SyncShapes.memory).first { $0.fields["day"]?.string == "episodic/2026-11-21.md" })
        let big = String(repeating: "x", count: 48_000)
        try write("# Acme\nA client.\n" + big, "companies/acme.md", in: b)
        try write("# Jane\nA friend.\n\(Memory.mailMark)\n", "people/jane.md", in: b)
        try write("## 09:00 Morning\nCoffee.\n" + big, "episodic/2026-11-21.md", in: b)
        try SyncShapes.reconcileMemory(jb, in: b)
        #expect(alive(jb, "companies/acme.md") == "# Acme\nA client.\n")
        #expect(alive(jb, "people/jane.md") == "# Jane\nA friend.\n")
        #expect(alive(jb, entry.id) != nil)
    }

    /// Pages a Mac took out before the fix come back from the journal.
    @Test func removedPagesAreFoundForRestore() throws {
        let a = try folder("a"), b = try folder("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("# Acme\nA client.\n", "companies/acme.md", in: a)
        try write("# 2026-11-10\n\n## 09:00 Note\nKept.\n", "episodic/2026-11-10.md", in: a)
        try seeds(in: b)
        let ja = try Journal(path: nil, device: "mac-a"), jb = try Journal(path: nil, device: "mac-b")
        let start = Date().addingTimeInterval(-1)
        try SyncShapes.reconcileMemory(ja, in: a)
        try send(ja, to: jb)
        try jb.reconcile(SyncShapes.memory, SyncShapes.memory(in: b)) // the old read
        try draw(try send(jb, to: ja), into: a, journal: ja)
        #expect(read("companies/acme.md", in: a) == nil)
        try SyncShapes.reconcileMemory(ja, in: a) // A's next read, without them
        let lost = SyncShapes.removedMemory(ja.all(SyncShapes.memory), since: start, in: a)
        #expect(Set(lost.map { $0.fields["day"]?.string ?? $0.id }) == ["companies/acme.md", "episodic/2026-11-10.md"])
        #expect(SyncShapes.removedMemory(ja.all(SyncShapes.memory), since: Date().addingTimeInterval(60), in: a).isEmpty)
        // Written back and read: alive again, for every Mac.
        try write("# Acme\nA client.\n", "companies/acme.md", in: a)
        try SyncShapes.reconcileMemory(ja, in: a)
        #expect(alive(ja, "companies/acme.md") == "# Acme\nA client.\n")
    }
}
