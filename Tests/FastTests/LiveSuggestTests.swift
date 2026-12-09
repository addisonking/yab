import Foundation
import Testing
@testable import Fast

struct LiveSuggestTests {
    @Test func historyRanksSourcesAndRepositories() {
        let uses = LiveSuggest.uses([
            ("https://github.com/2labs-dev/fast/pull/12", 40),
            ("https://github.com/2labs-dev/fast/pulls", 20),
            ("https://github.com/2labs-dev/fast-web/pull/3", 15),
            ("https://github.com/notifications", 9),
            ("https://github.com/2labs-dev/fast/issues/7", 4),
            ("https://linear.app/2labs/issue/YAB-412", 30),
            ("https://www.figma.com/design/abc/Sidebar", 3),
            ("https://example.com/", 99),
        ])
        #expect(uses.map(\.source) == ["github.pulls", "linear", "github.issues", "figma"])
        #expect(uses[0].visits == 84)
        #expect(uses[0].groups == ["2labs-dev/fast", "2labs-dev/fast-web"])
        #expect(uses[1].groups == ["2labs"])
    }

    @Test func followedRepositoriesLeavePullRequests() {
        let visits: [(url: String, count: Int)] = [
            ("https://github.com/2labs-dev/2labs/pull/12", 40),
            ("https://github.com/serenacloud/2labs", 5),
            ("https://github.com/2labs-dev/fast/pull/3", 6),
        ]
        let uses = LiveSuggest.uses(visits, followed: ["2labs-dev/2labs", "serenacloud/2labs"])
        #expect(uses.first?.visits == 6)
        #expect(uses.first?.groups == ["2labs-dev/fast"])
        #expect((uses.first?.visits ?? 0) < LiveSuggest.enough)
    }

    @Test func repositoriesSkipGitHubsOwnPages() {
        let repos = LiveSuggest.repos([
            ("https://github.com/vercel/next.js/pull/1", 6),
            ("https://github.com/settings/profile", 50),
            ("https://github.com/2labs-dev/2labs", 52),
            ("https://gitlab.com/a/b", 80),
        ])
        #expect(repos.map(\.name) == ["2labs-dev/2labs", "vercel/next.js"])
    }

    @Test func typedRepositories() {
        #expect(LiveFolders.repo("2labs-dev/fast") == "2labs-dev/fast")
        #expect(LiveFolders.repo(" https://github.com/vercel/next.js/pulls?q=is%3Aopen ") == "vercel/next.js")
        #expect(LiveFolders.repo("github.com/anthropics/claude-code.git") == "anthropics/claude-code")
        #expect(LiveFolders.repo("fast") == nil)
        #expect(LiveFolders.repo("settings/profile") == nil)
        #expect(LiveFolders.repo("a b/c") == nil)
    }
}
