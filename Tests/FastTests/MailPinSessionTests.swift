import AppKit
import Testing
@testable import Fast

/// Mail's pin is a saved door, while its loose page is recreated in Mail's
/// own space. Exercise the real row writer and reader, not a seeded entry.
@MainActor
@Suite(.serialized)
struct MailPinSessionTests {
    private func fixture(_ body: (Browser) throws -> Void) throws {
        try #require(Store.testing && Store.world != nil && Store.settings !== UserDefaults.standard)
        let keys = ["mail", MailExperiment.key]
        let values = keys.map { Store.settings.object(forKey: $0) }
        Store.settings.set(true, forKey: "mail")
        Store.settings.set(true, forKey: MailExperiment.key)
        let id = UUID(), browser = Browser(windowID: id)
        let home = browser.spaceID
        defer {
            (browser.tabs + browser.parkedTabs).forEach { $0.close() }
            Session.settle()
            let suffix = home == Space.firstID ? "" : "-\(home.uuidString)"
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString)\(suffix).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            for (key, value) in zip(keys, values) { Store.settings.set(value, forKey: key) }
        }
        try body(browser)
    }

    private func page(_ url: URL, pin: String?, shy: Bool = false, in browser: Browser) -> Tab {
        let tab = Tab(shy: shy)
        browser.prepare(tab)
        tab.restore(url: url, title: "Saved door")
        tab.pin = pin
        return tab
    }

    @Test(arguments: ["yab://mail", "yab://mail/"])
    func aMailPinIsWrittenAndRestoredWithItsIdentityAndPosition(_ address: String) throws {
        try fixture { browser in
            let before = page(URL(string: "https://before.example.test/")!, pin: "B", in: browser)
            let mailURL = try #require(URL(string: address))
            let mail = page(mailURL, pin: "M", in: browser)
            mail.name = "Inbox"
            let after = page(URL(string: "https://after.example.test/")!, pin: nil, in: browser)
            browser.lay([before, mail, after])
            browser.activeID = after.id
            let ids = browser.tabs.map(\.id)
            #expect(browser.pages(in: browser.spaceID).map(\.url) == [before.pending!, mailURL, after.pending!])
            Session.land { browser.writeSession(now: true) }
            let saved = Session.read(space: browser.spaceID, window: browser.windowID)
            #expect(saved.tabs.map(\.url) == ["https://before.example.test/", address, "https://after.example.test/"])
            #expect(saved.tabs.map(\.id) == ids.map(\.uuidString))
            browser.tabs.forEach { $0.close() }
            browser.lay([])
            let restored = browser.loadRow(browser.spaceID)
            defer { restored.tabs.forEach { $0.close() } }
            #expect(restored.tabs.map(\.id) == ids)
            let door = try #require(restored.tabs.first { MailPage.isMail($0.pending ?? $0.address) })
            #expect(door.pin == "M" && door.name == "Inbox")
            #expect(restored.active == after.id)
        }
    }

    @Test func removingThePinDoesNotPersistMailAsALooseTab() throws {
        try fixture { browser in
            let mail = page(MailPage.url, pin: "M", in: browser)
            browser.lay([mail])
            Session.land { browser.writeSession(now: true) }
            #expect(Session.read(space: browser.spaceID, window: browser.windowID).tabs.count == 1)
            mail.pin = nil
            Session.land { browser.writeSession(now: true) }
            #expect(Session.read(space: browser.spaceID, window: browser.windowID).tabs.isEmpty)
            #expect(browser.loadRow(browser.spaceID).tabs.isEmpty)
        }
    }

    @Test func aPrivateMailPinAndOtherInternalPinsAreNotWritten() throws {
        try fixture { browser in
            let mail = page(MailPage.url, pin: "M", shy: true, in: browser)
            #expect(browser.sessionEntry(mail, id: mail.id) == nil)
            let other = page(URL(string: "yab://history")!, pin: "H", in: browser)
            defer { mail.close(); other.close() }
            #expect(browser.sessionEntry(other, id: other.id) == nil)
            let pagesOnly: (URL) -> Bool = Session.writes
            #expect(!pagesOnly(MailPage.url))
            #expect(!Session.writes(URL(string: "about:blank")!))
            #expect(!Session.writes(URL(string: "data:text/html,private")!))
            for address in ["yab://mail#thread=account%7Cmessage", "yab://mail/split/account/id",
                            "yab://mail?account=private", "yab://private@mail"] {
                let deepLink = page(URL(string: address)!, pin: "M", in: browser)
                defer { deepLink.close() }
                #expect(browser.sessionEntry(deepLink, id: deepLink.id) == nil)
            }
        }
    }

    @Test func turningMailOffStillHidesItsSavedPin() throws {
        try fixture { browser in
            let mail = page(MailPage.url, pin: "M", in: browser)
            browser.lay([mail])
            Session.land { browser.writeSession(now: true) }
            #expect(Session.read(space: browser.spaceID, window: browser.windowID).tabs.count == 1)
            browser.prefs.usesMail = false
            let row = browser.loadRow(browser.spaceID)
            defer { row.tabs.forEach { $0.close() } }
            #expect(row.tabs.isEmpty)
        }
    }

    @Test func aSpaceContainingOnlyItsMailPinCanBeRecovered() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mail-pin-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID()
        let row = Session.Shape(tabs: [.init(url: MailPage.url.absoluteString, title: "Mail", pin: "M")], active: 0)
        try JSONEncoder().encode(row).write(to: folder.appendingPathComponent("session-\(id.uuidString).json"))
        let recovered = try #require(SpaceRecovery.read(at: folder.appendingPathComponent("spaces.json")))
        #expect(recovered.map(\.id) == [id])
        #expect(recovered.first?.ownSignIns == true)
    }

    @Test func aSavedMailDoorDoesNotCarryMessageMetadataIntoSync() throws {
        try fixture { browser in
            let mail = page(MailPage.url, pin: "M", in: browser)
            defer { mail.close() }
            mail.name = "Inbox"
            mail.takeHome(.init(url: MailPage.url.absoluteString, title: "Mail", pin: "M",
                                home: "yab://mail#thread=fixture-account%7Cfixture-message", homeTitle: "Private fixture subject"))
            let entry = try #require(browser.sessionEntry(mail, id: mail.id))
            #expect(entry.url == MailPage.url.absoluteString && entry.title == "Mail")
            #expect(entry.home == nil && entry.homeTitle == nil)
            #expect(entry.name == "Inbox")
        }
    }
}
