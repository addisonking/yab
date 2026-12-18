import Foundation
import Testing
@testable import Fast

@MainActor struct HistoryPersistenceTests {
    @Test func importedHistorySurvivesRestartAndForgetting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        let now = Date()
        let places = (0..<3_100).map { index in
            Chromium.Place(url: URL(string: "https://import.example/page-\(index)")!, title: "Page \(index)",
                           count: index + 1, typed: index % 3 + 1, last: now.addingTimeInterval(-Double(index)))
        }
        let history = History(file: file)
        history.take(History.gather(places))
        await history.flush()
        let reopened = History(file: file)
        #expect(reopened.everything().count == 3_100)
        #expect(reopened.title(of: places.last!.url) == "Page 3099")
        let rows = try JSONDecoder().decode([Visit].self, from: Data(contentsOf: file))
        #expect(rows.first(where: { $0.url == places.last!.url.absoluteString })?.typed == 1)
        reopened.forget("import.example/page-3099")
        await reopened.flush()
        #expect(History(file: file).everything().count == 3_099)
        reopened.forget()
        await reopened.flush()
        #expect(History(file: file).everything().isEmpty)
    }

    @Test func olderFilesWithDuplicateKeysStillLoad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("history.json")
        let old = Visit(url: "https://same.example/", key: "same.example", title: "Old", count: 1,
                        last: Date(timeIntervalSince1970: 1), typed: nil)
        var recent = old
        recent.title = "Recent"
        recent.last = Date(timeIntervalSince1970: 2)
        try JSONEncoder().encode([old, recent]).write(to: file)
        #expect(History(file: file).title(of: URL(string: old.url)!) == "Recent")
    }
}

/// GitHub #1336: a page load appends the places it changed to a journal
/// beside history.json instead of writing every place again.
@MainActor struct HistoryJournalTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func seed(_ file: URL, count: Int) throws {
        let now = Date()
        let rows = (0..<count).map { index in
            Visit(url: "https://seed.example/\(index)", key: "seed.example/\(index)", title: "Seed \(index)", count: 1,
                  last: now.addingTimeInterval(-Double(index)), typed: nil)
        }
        try JSONEncoder().encode(rows).write(to: file)
    }

    @Test func aPageLoadAppendsAndLeavesTheFile() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        try seed(file, count: 5_000)
        let before = try Data(contentsOf: file)
        let history = History(file: file)
        history.record(URL(string: "https://new.example/page")!, title: "New page")
        await history.flush()
        #expect(try Data(contentsOf: file) == before)
        let journal = file.appendingPathExtension("journal")
        let appended = try Data(contentsOf: journal)
        #expect(appended.count < 2_000)
        history.record(URL(string: "https://new.example/other")!, title: "Other")
        await history.flush()
        #expect(try Data(contentsOf: journal).count > appended.count)
        let reopened = History(file: file)
        #expect(reopened.everything().count == 5_002)
        #expect(reopened.title(of: URL(string: "https://new.example/other")!) == "Other")
    }

    @Test func forgettingWritesTheFileAndLeavesNoJournal() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        try seed(file, count: 100)
        let history = History(file: file)
        history.record(URL(string: "https://secret.example/page")!, title: "Secret")
        await history.flush()
        let journal = file.appendingPathExtension("journal")
        #expect(FileManager.default.fileExists(atPath: journal.path))
        history.forget("secret.example/page")
        await history.flush()
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        #expect(try !String(decoding: Data(contentsOf: file), as: UTF8.self).contains("secret.example/page"))
        #expect(History(file: file).everything().count == 100)
    }

    @Test func aLineCutShortByACrashIsLeftOut() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        try seed(file, count: 10)
        let whole = Visit(url: "https://kept.example/", key: "kept.example", title: "Kept", count: 2, last: Date(), typed: nil)
        var lines = try JSONEncoder().encode([whole])
        lines.append(0x0A)
        lines.append(Data(#"[{"url":"https://cut.example/","key":"cut"#.utf8))
        try lines.write(to: file.appendingPathExtension("journal"))
        let read = try #require(HistoryDisk.read(file))
        #expect(read.visits.count == 11)
        #expect(read.visits["kept.example"]?.title == "Kept")
    }

    @Test func aLongJournalIsFoldedIntoTheFile() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json")
        try seed(file, count: 10)
        let history = History(file: file)
        for index in 0..<2_500 {
            history.record(URL(string: "https://many.example/\(index)/" + String(repeating: "x", count: 80))!, title: "Many \(index)")
            if index % 250 == 0 { await history.flush() }
        }
        await history.flush()
        let journal = file.appendingPathExtension("journal")
        let size = ((try? FileManager.default.attributesOfItem(atPath: journal.path))?[.size] as? Int) ?? 0
        #expect(size <= HistoryDisk.minimumJournal)
        #expect(History(file: file).everything().count == 2_510)
    }
}
