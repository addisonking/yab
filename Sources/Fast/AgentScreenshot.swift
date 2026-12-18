import AppKit

/// Keep pixels in memory until authorization is checked again at delivery.
/// In particular, a file must not be written before this returns an image.
@MainActor
enum AgentImageGate {
    static func capture(_ page: any PageHandle, shot: PageShot,
                        allowed: @escaping @MainActor () async -> Bool) async throws -> NSImage {
        guard await allowed() else { throw AgentSecrets.Refused(page) }
        let (image, error) = await withCheckedContinuation { continuation in
            page.snapshot(shot) { image, error in continuation.resume(returning: (image, error)) }
        }
        guard await allowed() else { throw AgentSecrets.Refused(page) }
        guard let image else { throw error ?? NSError(domain: "AgentScreenshot", code: 1,
                                                      userInfo: [NSLocalizedDescriptionKey: "no picture"]) }
        return image
    }
}

/// An agent's picture of a tab is read like its text: never of an
/// extension's page or frame or a page with a recovery-phrase or private-key
/// field, on either engine, with the reasons snapshot and text give.
@MainActor
enum AgentScreenshot {
    static func capture(_ tab: Tab, width: Double?) async throws -> NSImage {
        let page = tab.page
        var shot = PageShot(width: width.map { CGFloat($0) })
        shot.scrollMayMove = true
        guard let chromium = page as? ChromiumPage else { return try await webKit(tab, page, shot: shot) }
        var receipt: Set<String>?
        return try await AgentImageGate.capture(chromium, shot: shot) {
            guard !tab.gone, tab.builtPage === chromium, !tab.wallet.agentScreenshotBlocked,
                  await AgentSecrets.check(chromium), case let frames = (try? await chromium.agentFrames()) ?? [],
                  // A frame with no script context is left out of the
                  // receipt, as the guard leaves it out; it is not a refusal.
                  case let tokens = Set(frames.compactMap({ try? chromium.scripts.token($0, tab: chromium.remoteID) })),
                  !tab.gone, tab.builtPage === chromium, !tab.wallet.agentScreenshotBlocked else { return false }
            // A safe replacement document cannot authorize pixels captured
            // from the old document or its old frame inventory.
            if let receipt, receipt != tokens { return false }
            receipt = tokens
            return true
        }
    }

    /// WebKit names a document by its committed navigation and its frames
    /// by address: pixels count only when the document the guard passed
    /// before the capture is still the one it passes after.
    private static func webKit(_ tab: Tab, _ page: any PageHandle, shot: PageShot) async throws -> NSImage {
        struct Receipt: Equatable { let navigation: PageNavigation?; let url: URL?; let frames: [String] }
        var receipt: Receipt?
        return try await AgentImageGate.capture(page, shot: shot) {
            guard !tab.gone, tab.builtPage === page, !tab.wallet.agentScreenshotBlocked else { return false }
            let navigation = page.webKit?.navigationEvents.documentNavigation, url = page.url
            guard await AgentSecrets.check(page) else { return false }
            let frames = await withCheckedContinuation { continuation in
                page.childFrames { continuation.resume(returning: $0) }
            }
            let now = Receipt(navigation: navigation, url: url, frames: frames.map { $0.url?.absoluteString ?? "" }.sorted())
            guard !tab.gone, tab.builtPage === page, !tab.wallet.agentScreenshotBlocked,
                  page.webKit?.navigationEvents.documentNavigation == navigation, page.url == url else { return false }
            if let receipt, receipt != now { return false }
            receipt = now
            return true
        }
    }
}
