import Foundation
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct SpaceHistoryTests {
    @Test func linkedSpacesShareHistoryAndBackgroundPagesKeepTheirProfile() {
        let owner = Space(id: UUID(), name: "Owner", icon: "💼", ownSignIns: true)
        let member = Space(id: UUID(), name: "Projects", icon: "📁", ownSignIns: true, signInWith: owner.id)
        let third = Space(id: UUID(), name: "Travel", icon: "✈️", ownSignIns: true)
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        browser.spaces = [owner, member, third]
        browser.spaceID = owner.id
        let history = browser.history
        let url = URL(string: "https://profile-history-" + UUID().uuidString.lowercased() + ".test/")!
        history.record(url, title: "Profile history", space: owner.id)
        let tab = Tab(bench: true, configuration: Web.configuration(store: Spaces.store(for: owner.id)))
        defer { tab.close() }
        browser.spaceID = member.id
        #expect(browser.history === history)
        #expect(browser.history.remembers(History.key(for: url)))
        browser.spaceID = third.id
        #expect(browser.history !== history)
        #expect(!browser.history.remembers(History.key(for: url)))
        #expect(browser.history(for: tab) === history)
        #expect(RecentMenu.following(history) !== RecentMenu.following(browser.history))
        #expect(History.profile(Space.firstID) === History.shared)
    }

    @Test func aTestHistoryOverrideStillAppliesToEverySpaceAndPage() {
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let injected = History([])
        browser.history = injected
        let tab = Tab(bench: true)
        defer { tab.close() }
        #expect(browser.history === injected)
        #expect(browser.history(for: tab) === injected)
    }

    @Test func commandCenterHistoryStaysScopedToActiveProfile() async throws {
        try #require(Store.testing)
        let profileA = Space(id: Space.firstID, name: "Personal", icon: "🏠", ownSignIns: false)
        let profileB = Space(id: UUID(), name: "Work", icon: "💼", ownSignIns: true)
        let browser = Browser(windowID: UUID())
        let suggest = browser.prefs.searchSuggest
        browser.prefs.searchSuggest = false
        let token = "profileleak" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)
        let urlA = URL(string: "https://\(token).test/page")!
        let titleA = "Unique \(token) Title"
        defer {
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            browser.prefs.searchSuggest = suggest
            History.shared.forget(History.key(for: urlA))
            Diary.shared.forget(keys: [Diary.key(urlA)])
            try? FileManager.default.removeItem(at: Store.file("diary-\(profileB.id.uuidString).sqlite"))
            try? FileManager.default.removeItem(at: Store.file("diary-\(profileB.id.uuidString).sqlite-wal"))
            try? FileManager.default.removeItem(at: Store.file("diary-\(profileB.id.uuidString).sqlite-shm"))
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        browser.spaces = [profileA, profileB]
        browser.spaceID = profileA.id

        browser.history.record(urlA, title: titleA, space: profileA.id)
        browser.diary.visit(urlA, title: titleA, tab: UUID(), space: profileA.id, quiet: true)
        await withCheckedContinuation { done in
            browser.diary.list(before: nil) { _ in done.resume() }
        }

        // In Profile A, Command Center search, History place, and field candidates see the visit.
        browser.openFresh()
        browser.replaceTyped(String(token))
        #expect(browser.offers.contains { $0.url == urlA })

        browser.enterPlace(.history)
        await withCheckedContinuation { done in
            browser.diary.list(before: nil) { _ in done.resume() }
        }
        #expect(browser.query.stock.visits.contains { $0.title == titleA })

        let candidatesA = await Candidates.gather(titleA, browser: browser, people: [], hosts: [])
        #expect(candidatesA.pages.contains { $0.url == urlA.absoluteString })

        // Switch to Profile B: Profile A's visit must not leak into History place or candidates.
        browser.dismiss()
        browser.spaceID = profileB.id
        browser.openFresh()
        browser.replaceTyped(String(token))
        #expect(!browser.offers.contains { $0.url == urlA })

        browser.enterPlace(.history)
        await withCheckedContinuation { done in
            browser.diary.list(before: nil) { _ in done.resume() }
        }
        #expect(!browser.query.stock.visits.contains { $0.title == titleA })

        let candidatesB = await Candidates.gather(titleA, browser: browser, people: [], hosts: [])
        #expect(!candidatesB.pages.contains { $0.url == urlA.absoluteString })

        // Switching back to Profile A refreshes History place to show Profile A's visits again.
        browser.spaceID = profileA.id
        await withCheckedContinuation { done in
            browser.diary.list(before: nil) { _ in done.resume() }
        }
        #expect(browser.query.stock.visits.contains { $0.title == titleA })
    }

    @Test func switchingProfileRefreshesOpenCommandCenterOffers() throws {
        try #require(Store.testing)
        let profileA = Space(id: UUID(), name: "Alpha", icon: "💼", ownSignIns: true)
        let profileB = Space(id: UUID(), name: "Beta", icon: "✈️", ownSignIns: true)
        let browser = Browser(windowID: UUID())
        let suggest = browser.prefs.searchSuggest
        browser.prefs.searchSuggest = false
        let token = "switchrefresh" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)
        let urlA = URL(string: "https://\(token).test/page")!
        let titleA = "Switch \(token) Title"
        defer {
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            browser.prefs.searchSuggest = suggest
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        browser.spaces = [profileA, profileB]
        browser.spaceID = profileA.id
        browser.history.record(urlA, title: titleA, space: profileA.id)

        browser.openFresh()
        browser.replaceTyped(String(token))
        #expect(browser.offers.contains { $0.url == urlA })

        browser.spaceID = profileB.id
        #expect(!browser.offers.contains { $0.url == urlA })

        browser.spaceID = profileA.id
        #expect(browser.offers.contains { $0.url == urlA })
    }

    @Test func profileDiarySeedsFromItsOwnHistoryWhenFirstOpened() async throws {
        try #require(Store.testing)
        let profileA = Space(id: Space.firstID, name: "Personal", icon: "🏠", ownSignIns: false)
        let profileB = Space(id: UUID(), name: "Work", icon: "💼", ownSignIns: true)
        let browser = Browser(windowID: UUID())
        let token = "seedprofile" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)
        let urlB = URL(string: "https://\(token).test/earlier")!
        let titleB = "Earlier \(token) Visit"
        defer {
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            History.erase(profileB.id)
            Diary.erase(profileB.id)
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        browser.spaces = [profileA, profileB]
        browser.spaceID = profileA.id

        // Record an earlier visit in profile B's History and start with a fresh diary for B.
        History.profile(profileB.id).record(urlB, title: titleB, space: profileB.id)
        Diary.erase(profileB.id)

        // Switch to profile B later: opening its diary seeds from History.profile(B).
        browser.spaceID = profileB.id
        let diaryB = browser.diary
        // Wait for the seed hop (diary queue -> main -> diary queue) to finish.
        for _ in 0..<20 {
            let rows: [[String: Any]] = await withCheckedContinuation { done in
                diaryB.list(before: nil) { done.resume(returning: $0) }
            }
            if rows.contains(where: { $0["url"] as? String == urlB.absoluteString }) { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        browser.openFresh()
        browser.enterPlace(.history)
        await withCheckedContinuation { done in
            diaryB.list(before: nil) { _ in done.resume() }
        }
        #expect(browser.query.stock.visits.contains { $0.title == titleB })

        let candidatesB = await Candidates.gather(titleB, browser: browser, people: [], hosts: [])
        #expect(candidatesB.pages.contains { $0.url == urlB.absoluteString })
    }

    @Test func pruneOtherProfilesRemovesOtherProfileVisitsFromSharedDiary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diary-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let diary = Diary.scratch(folder.appendingPathComponent("diary.sqlite"))
        let spaceB = UUID()
        let urlA = URL(string: "https://keep-a.test/page")!
        let urlB = URL(string: "https://drop-b.test/page")!
        diary.visit(urlA, title: "Keep Alpha", tab: UUID(), space: Space.firstID, quiet: true)
        diary.visit(urlB, title: "Drop Beta", tab: UUID(), space: spaceB, quiet: true)

        await withCheckedContinuation { done in
            diary.pruneOtherProfiles(spaces: [spaceB.uuidString]) { done.resume() }
        }

        let rows: [[String: Any]] = await withCheckedContinuation { done in
            diary.list(before: nil) { done.resume(returning: $0) }
        }
        #expect(rows.contains { $0["url"] as? String == urlA.absoluteString })
        #expect(!rows.contains { $0["url"] as? String == urlB.absoluteString })

        let hits = await diary.pages("Drop Beta", limit: 8)
        #expect(hits.isEmpty)
    }
}
