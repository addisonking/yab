import Testing
@testable import MailCore

// HTML as the plain words a mail's snippet, its text and the agents read
// (HTMLText.plain).
struct HTMLTextTests {
    @Test func namedEntitiesAMailUsesAreRead() {
        #expect(HTMLText.plain("<p>Don&rsquo;t miss our sale &mdash; &euro;12 off&hellip;</p>") == "Don\u{2019}t miss our sale \u{2014} \u{20AC}12 off\u{2026}")
        #expect(HTMLText.plain("&amp;lt;b&amp;gt; &lt;i&gt; &#X41;&#65; &unknown;") == "&lt;b&gt; <i> AA &unknown;")
    }

    /// A newsletter pads its preview line so the mail's own words don't
    /// show after it: none of that is words.
    @Test func previewPaddingIsNotWords() {
        let html = "<div style=\"display:none\">Fresh picks inside" + String(repeating: " &#847; &zwnj; &nbsp;", count: 40) + "</div><p>Hello</p>"
        #expect(HTMLText.plain(html) == "Fresh picks inside\nHello")
        #expect(HTMLText.plain("<td>Total:</td>\t\t<td>\u{00A0}\u{00A0} $5</td>") == "Total: $5")
    }

    /// A zero-width mark inside a word is part of how it is written.
    @Test func zeroWidthMarksInWordsStay() {
        let persian = "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}"
        #expect(HTMLText.plain("<p>\(persian)</p>") == persian)
        // Written by name, as a mail's HTML may, it is the same mark.
        #expect(HTMLText.plain("<p>\u{0645}\u{06CC}&zwnj;\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}</p>") == persian)
        #expect(HTMLText.plain("&#128105;&zwj;&#128187;") == "\u{1F469}\u{200D}\u{1F4BB}")
        let thai = "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}\u{200B}\u{0E04}\u{0E23}\u{0E31}\u{0E1A}"
        #expect(HTMLText.plain("<p>\(thai)</p>") == thai)
    }
}
