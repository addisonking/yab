import AppKit
import Foundation
import PDFKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct Seam2PDFSourceTests {
    @Test(arguments: [PageEngineKind.webKit, .chromium])
    func nativePDFSourceDoesNotConstructEitherEngine(engine: PageEngineKind) async throws {
        let bytes = Data("Disposable native source fixture".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("seam2-source-\(UUID().uuidString).pdf")
        try bytes.write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        var builds = 0
        let factory = PageEngineFactory(kinds: [engine]) { tab, kind in
            builds += 1
            if kind == .webKit { return tab.buildWebKitPage() }
            return ChromiumPage(tab: tab)
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(configuration: configuration, engine: engine, factory: factory)
        defer { tab.close() }
        tab.restore(url: file, title: "PDF source fixture")
        #expect(tab.engineKind == engine)
        let received: Data? = await withCheckedContinuation { continuation in
            PDFPaper.bytes(of: tab) { continuation.resume(returning: $0) }
        }
        // No displayed native page owns these bytes, for either engine.
        #expect(received == nil)
        #expect(builds == 0 && tab.builtPage == nil)
    }

    @Test func aCommittedNativePDFReturnsItsOriginalBytesWithoutAnotherBuild() async throws {
        let bytes = try #require(PDFSignTests.contract().dataRepresentation())
        try #require(PDFDocument(data: bytes)?.pageCount == 1)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("seam2-loaded-\(UUID().uuidString).pdf")
        try bytes.write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            browser.letGo()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        }
        var builds = 0
        let factory = PageEngineFactory(kinds: [.webKit]) { tab, _ in
            builds += 1
            return tab.buildWebKitPage()
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(configuration: configuration, engine: .webKit, factory: factory)
        try #require(builds == 0 && tab.builtPage == nil)
        // Enter through the actual owning Browser, so navigation identity
        // and the displayed PDF state come from native delegate delivery.
        browser.moveIn(tab)
        let web = requireNativeWebKitFixture(tab, "Seam2PDFSourceTests")
        try #require(web.navigationDelegate === web.navigationEvents)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 700, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        web.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = web
        window.orderFront(nil)
        defer { window.close() }
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        let loaded = try await Loaded.until(15) {
            !web.isLoading && web.committedURL?.path == file.path && web.url?.path == file.path
                && tab.address?.path == file.path && web.webKitShowsPDF
        }
        try #require(loaded, "The actual native PDF navigation must commit before bytes are requested")
        try #require(builds == 1 && tab.builtPage === web)
        try #require(web.navigationEvents.documentNavigation != nil)
        let received: Data? = await withCheckedContinuation { continuation in
            PDFPaper.bytes(of: tab) { continuation.resume(returning: $0) }
        }
        #expect(received == bytes)
        #expect(builds == 1 && tab.builtPage === web)
    }
}
