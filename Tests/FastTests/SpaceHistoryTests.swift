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

    @Test(.timeLimit(.minutes(1))) func commandCenterHistoryStaysScopedToActiveProfile() async throws {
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
            History.erase(profileB.id)
            Diary.erase(profileB.id)
            Session.settle()
            Session.erase(space: profileA.id)
            Session.erase(space: profileB.id)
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

        // The shared profile's rows go before the test returns, not on a later save.
        History.shared.forget(History.key(for: urlA))
        await History.shared.flush()
        await withCheckedContinuation { done in
            Diary.shared.forget(keys: [Diary.key(urlA)]) { done.resume() }
        }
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
            History.erase(profileA.id)
            History.erase(profileB.id)
            Diary.erase(profileA.id)
            Diary.erase(profileB.id)
            Session.settle()
            Session.erase(space: profileA.id)
            Session.erase(space: profileB.id)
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

    @Test(.timeLimit(.minutes(1))) func profileDiarySeedsFromItsOwnHistoryWhenFirstOpened() async throws {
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
            Session.settle()
            Session.erase(space: profileA.id)
            Session.erase(space: profileB.id)
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        browser.spaces = [profileA, profileB]
        browser.spaceID = profileA.id

        // Record an earlier visit in profile B's History and start with a fresh diary for B.
        History.profile(profileB.id).record(urlB, title: titleB, space: profileB.id)
        Diary.erase(profileB.id)

        // Switch to profile B later and open History immediately: seeding
        // finishes asynchronously and refreshes the open History view.
        var seeded: NSObjectProtocol?
        await withCheckedContinuation { done in
            seeded = NotificationCenter.default.addObserver(forName: Diary.seeded, object: Diary.profile(profileB.id), queue: nil) { _ in
                done.resume()
            }
            browser.spaceID = profileB.id
            browser.openFresh()
            browser.enterPlace(.history)
        }
        seeded.map(NotificationCenter.default.removeObserver)
        // The open History's own reload was asked first, so its rows land before this one's.
        await withCheckedContinuation { done in
            browser.diary.list(before: nil) { _ in done.resume() }
        }
        #expect(browser.query.stock.visits.contains { $0.title == titleB })

        let candidatesB = await Candidates.gather(titleB, browser: browser, people: [], hosts: [])
        #expect(candidatesB.pages.contains { $0.url == urlB.absoluteString })
    }

    @Test(.timeLimit(.minutes(1))) func splitOtherProfilesMovesVisitsAndDetailsIntoTargetDiary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diary-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = Diary.scratch(folder.appendingPathComponent("diary.sqlite"))
        let profileBDiary = Diary.scratch(folder.appendingPathComponent("diary-b.sqlite"))
        let profileB = UUID()
        let urlA = URL(string: "https://keep-a.test/page")!
        let urlB = URL(string: "https://move-b.test/page")!
        let urlShared = URL(string: "https://shared-signed-in.test/inbox")!
        shared.visit(urlA, title: "Keep Alpha", tab: UUID(), space: Space.firstID, quiet: true)
        shared.visit(urlB, title: "Move Beta", tab: UUID(), space: profileB, quiet: true)
        shared.read(urlB, text: "This paragraph has enough characters to store unique migrated body words xylophone.")
        shared.visit(urlShared, title: "Shared Inbox", tab: UUID(), space: Space.firstID, quiet: true)
        shared.visit(urlShared, title: "Shared Inbox", tab: UUID(), space: profileB, quiet: true)
        shared.read(urlShared, text: "This paragraph holds private signed-in body content quetzalcoatl that must not cross profiles.")
        // Seeded from B's own History before the split ran: no space, replaced by the real visit.
        profileBDiary.absorb([History.Trace(key: History.key(for: urlB), title: "Move Beta", url: urlB, last: Date(), count: 1)])

        await withCheckedContinuation { done in
            shared.splitOtherProfiles(spacesByProfile: [profileB: [profileB.uuidString]], target: { _ in profileBDiary }) {
                done.resume()
            }
        }

        let sharedRows: [[String: Any]] = await withCheckedContinuation { done in
            shared.list(before: nil) { done.resume(returning: $0) }
        }
        #expect(sharedRows.contains { $0["url"] as? String == urlA.absoluteString })
        #expect(sharedRows.contains { $0["url"] as? String == urlShared.absoluteString })
        #expect(!sharedRows.contains { $0["url"] as? String == urlB.absoluteString })
        #expect(await shared.pages("Move Beta", limit: 8).isEmpty)
        #expect(await shared.pages("private quetzalcoatl", limit: 8).isEmpty)

        let movedRows: [[String: Any]] = await withCheckedContinuation { done in
            profileBDiary.list(before: nil) { done.resume(returning: $0) }
        }
        #expect(movedRows.filter { $0["url"] as? String == urlB.absoluteString }.map { $0["count"] as? Int64 } == [1])
        #expect(movedRows.contains { $0["url"] as? String == urlShared.absoluteString })
        let movedBodyHits = await profileBDiary.pages("migrated xylophone", limit: 8)
        #expect(movedBodyHits.contains { $0.url == urlB.absoluteString })
        #expect(await profileBDiary.pages("private quetzalcoatl", limit: 8).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func splitKeepsRowsWhenTheProfileDiaryCannotTakeThem() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diary-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = Diary.scratch(folder.appendingPathComponent("diary.sqlite"))
        // A folder, not a database: this diary never opens.
        let broken = Diary.scratch(folder)
        let healthy = Diary.scratch(folder.appendingPathComponent("diary-b.sqlite"))
        let profileB = UUID()
        let urlB = URL(string: "https://kept-b.test/page")!
        shared.visit(urlB, title: "Kept Beta", tab: UUID(), space: profileB, quiet: true)
        let split = { (target: Diary) in
            await withCheckedContinuation { done in
                shared.splitOtherProfiles(spacesByProfile: [profileB: [profileB.uuidString]], target: { _ in target }) {
                    done.resume()
                }
            }
        }
        let rows = { (diary: Diary) in
            await withCheckedContinuation { done in
                diary.list(before: nil) { done.resume(returning: $0) }
            }
        }

        await split(broken)
        #expect(await rows(shared).contains { $0["url"] as? String == urlB.absoluteString })

        // Next launch, the profile's diary opens and the split runs again.
        await split(healthy)
        #expect(!(await rows(shared)).contains { $0["url"] as? String == urlB.absoluteString })
        #expect(await rows(healthy).contains { $0["url"] as? String == urlB.absoluteString })
    }

    @Test(.timeLimit(.minutes(1))) func switchingProfileClearsThreadPagesAndSiteFilter() async throws {
        try #require(Store.testing)
        let profileA = Space(id: UUID(), name: "Alpha", icon: "💼", ownSignIns: true)
        let profileB = Space(id: UUID(), name: "Beta", icon: "✈️", ownSignIns: true)
        let browser = Browser(windowID: UUID())
        defer {
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            History.erase(profileA.id)
            History.erase(profileB.id)
            Diary.erase(profileA.id)
            Diary.erase(profileB.id)
            Session.settle()
            Session.erase(space: profileA.id)
            Session.erase(space: profileB.id)
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        browser.spaces = [profileA, profileB]
        browser.spaceID = profileA.id
        browser.openFresh()
        browser.enterPlace(.history)
        let now = Date()
        browser.query.stock.threadPages = DayThread(
            id: 1, day: "2026-12-12", space: profileA.id.uuidString, start: now, end: now,
            topic: "Alpha", name: "Alpha Thread", done: "", summary: "", named: 2, order: 0,
            pages: [DayThread.Page(key: "alpha.test/page", url: "https://alpha.test/page", title: "Alpha Page", host: "alpha.test", at: now, visits: 1, last: now)],
            acts: [], open: false
        )
        browser.query.stock.site = "alpha.test"
        browser.query.stock.sites = [("alpha.test", 1)]

        browser.spaceID = profileB.id
        #expect(browser.query.stock.threadPages == nil)
        #expect(browser.query.stock.site == nil)
        #expect(!browser.query.stock.sites.contains { $0.host == "alpha.test" })

        // Both diaries' seeding finishes before the defer erases them.
        for id in [profileA.id, profileB.id] {
            await withCheckedContinuation { done in
                Diary.profile(id).list(before: nil) { _ in done.resume() }
            }
        }
    }
}
