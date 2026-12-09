import Foundation
import YabStore

/// 0.56.0 ran Chromium 158 without patch 0137: the v10 cookie key was
/// declared unavailable, and the cookie store dropped every site whose saved
/// cookies it could not read. A profile 158 opened before this fix gets
/// WebKit's jar brought over once more, as the first launch on Chromium did,
/// adding only what Chromium lacks: a sign-in made again on 0.56.0 stays.
enum ChromiumCookieRecovery {
    static let doneKey = "chromium.cookies.recovered158"

    /// Read before this launch's first helper writes Local State over the
    /// last one's: its stats_version is the Chromium that ran the profile last.
    static let ran158: Bool = {
        let file = Store.file("Chromium").appendingPathComponent("Local State")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let metrics = json["user_experience_metrics"] as? [String: Any],
              let stability = metrics["stability"] as? [String: Any],
              let version = stability["stats_version"] as? String else { return false }
        return version.hasPrefix("158.")
    }()

    static func pending(_ profile: String) -> Bool {
        ran158 && !Store.settings.bool(forKey: doneKey + "." + profile)
    }

    static func finished(_ profile: String) {
        Store.settings.set(true, forKey: doneKey + "." + profile)
    }
}
