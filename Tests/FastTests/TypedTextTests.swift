import Foundation
import Testing
import WebKit
@testable import Fast

/// R3162: what was typed survives the page's process ending, in memory, for
/// the same document only, and only what forms.js may say (Tab.TypedText).
@MainActor
struct TypedTextTests {
    private let page = URL(string: "https://example.com/compose?to=a#draft")!

    @Test func keepsBoxesTheirWordsAndKinds() throws {
        let kept: [[String: Any]] = [
            ["key": "#name", "value": "Justin typed this", "kind": "box"],
            ["key": "textarea[name=\"note\"]", "value": "two\nlines", "kind": "box"],
            ["key": "#editor", "value": "words", "kind": "editable"],
            ["key": "#odd", "value": "x", "kind": "script"],
        ]
        let typed = try #require(Tab.TypedText.from(kept, at: page))
        #expect(typed.fields.count == 4)
        #expect(typed.fields[1]["value"] == "two\nlines")
        #expect(typed.fields[2]["kind"] == "editable")
        #expect(typed.fields[3]["kind"] == "box")
    }

    @Test func refusesWhatIsNotAPageOrNotWords() {
        #expect(Tab.TypedText.from([["key": "#a", "value": "x"]], at: URL(string: "yab://settings")) == nil)
        #expect(Tab.TypedText.from([["key": "#a", "value": "x"]], at: nil) == nil)
        #expect(Tab.TypedText.from([], at: page) == nil)
        #expect(Tab.TypedText.from("not a list", at: page) == nil)
        #expect(Tab.TypedText.from([["key": "", "value": "x"], ["key": "#a", "value": ""]], at: page) == nil)
        let long = String(repeating: "a", count: 50_001)
        #expect(Tab.TypedText.from([["key": "#a", "value": long]], at: page) == nil)
        let many = (0..<30).map { ["key": "#b\($0)", "value": "v"] as [String: Any] }
        #expect(Tab.TypedText.from(many, at: page)?.fields.count == 20)
    }

    @Test func belongsToTheSameDocumentWhateverItsFragment() throws {
        let typed = try #require(Tab.TypedText.from([["key": "#a", "value": "x"]], at: page))
        #expect(typed.matches(URL(string: "https://example.com/compose?to=a")))
        #expect(typed.matches(URL(string: "https://example.com/compose?to=a#other")))
        #expect(!typed.matches(URL(string: "https://example.com/compose?to=b")))
        #expect(!typed.matches(URL(string: "https://example.com/inbox")))
        #expect(!typed.matches(nil))
    }

    @Test func whatThePageSaysLastIsWhatIsKept() {
        let tab = Tab(shy: false, bench: true, factory: .webKitOnly)
        tab.heardTyped([["key": "#a", "value": "x"]], at: page)
        #expect(tab.typed?.fields.first?["value"] == "x")
        // Sent: the page says nothing is typed now.
        tab.heardTyped([], at: page)
        #expect(tab.typed == nil)
        // A tab with no address keeps nothing aside when its page ends.
        tab.heardTyped([["key": "#a", "value": "x"]], at: page)
        tab.noteTyped()
        #expect(tab.typedToReturn == nil)
    }

    @Test func aShyTabKeepsNothing() {
        let tab = Tab(shy: true, bench: true, factory: .webKitOnly)
        tab.heardTyped([["key": "#a", "value": "x"]], at: page)
        #expect(tab.typed == nil)
    }

    @Test func recoveryStaysInItsOriginalStoreAndProfile() throws {
        let one = WKWebsiteDataStore.nonPersistent(), other = WKWebsiteDataStore.nonPersistent()
        let typed = try #require(Tab.TypedText.from([["key": "#a", "value": "x"]], at: page, store: one, profile: "original"))
        #expect(typed.belongs(to: one, profile: "original"))
        #expect(!typed.belongs(to: other, profile: "original"))
        #expect(!typed.belongs(to: one, profile: "another"))
        let unowned = try #require(Tab.TypedText.from([["key": "#a", "value": "x"]], at: page))
        #expect(!unowned.belongs(to: one, profile: "original"))
    }
}
