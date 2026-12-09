import Foundation
import Testing
import YabStore
@testable import Fast

struct ThreadNamingPrivacyTests {
    private func isolated(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "ThreadNamingPrivacyTests." + UUID().uuidString
        let settings = UserDefaults(suiteName: name)!
        defer { settings.removePersistentDomain(forName: name) }
        try body(settings)
    }
    private func connected(_ settings: UserDefaults) -> ProviderLaunchPermit {
        settings.set(["claude"], forKey: "agents.explicit-connections.v1")
        settings.set("fixture", forKey: "agents.connection-generation.claude")
        return ProviderLaunchPermit(authority: "fixture", cli: "claude", epoch: "fixture", settings: settings)
    }

    @Test func backgroundAdmissionUsesTheExistingChoice() {
        isolated { settings in
            for level in AIUse.Level.allCases {
                AIUse.set(level, in: settings)
                #expect((AIUse.backgroundPermit(in: settings) != nil) == (level == .on))
            }
        }
    }

    @Test func returningOnNeverRevivesAnEarlierRequest() throws {
        try isolated { settings in
            let admission = try #require(AIUse.backgroundPermit(in: settings))
            let provider = try #require(connected(settings).forBackground(admission))
            AIUse.set(.off, in: settings)
            AIUse.set(.on, in: settings)
            var effects = 0
            #expect(!admission.valid)
            #expect(!provider.perform { effects += 1 })
            #expect(effects == 0)
            #expect(AIUse.backgroundPermit(in: settings)?.valid == true)
        }
    }

    @Test func anotherProfileCannotAuthorizeTheProvider() throws {
        try isolated { first in
            try isolated { other in
                let admission = try #require(AIUse.backgroundPermit(in: first))
                #expect(connected(other).forBackground(admission) == nil)
            }
        }
    }

    @Test func providerRevocationStillWinsOverBackgroundAdmission() throws {
        try isolated { settings in
            let admission = try #require(AIUse.backgroundPermit(in: settings))
            let provider = try #require(connected(settings).forBackground(admission))
            var effects = 0
            #expect(provider.perform { effects += 1 })
            settings.set(["claude"], forKey: "agents.revoked-connections.v1")
            #expect(!provider.perform { effects += 1 })
            #expect(effects == 1)
        }
    }

    @Test func unchangedChoiceKeepsTheCurrentRequest() throws {
        try isolated { settings in
            let admission = try #require(AIUse.backgroundPermit(in: settings))
            AIUse.set(.on, in: settings)
            var effects = 0
            #expect(admission.perform { effects += 1 })
            #expect(effects == 1)
        }
    }
}
