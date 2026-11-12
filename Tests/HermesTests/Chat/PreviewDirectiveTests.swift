import HermesChat
import HermesCore
import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// `::preview{file="…"}` in the app: what each target is drawn as, that the transcript keeps a reply's blocks steady while the
/// directive streams in, and that the card of a page never changes size.
@MainActor
@Suite("Preview directive", .serialized)
struct PreviewDirectiveTests {
    // MARK: Plan

    @Test("an HTML file is a page, an address a link, anything else a file")
    func plan() {
        #expect(PreviewPlan.make(file: "/tmp/chart.html", folder: nil) == .page(raw: "/tmp/chart.html", path: "/tmp/chart.html"))
        #expect(PreviewPlan.make(file: "http://localhost:5173", folder: "/work")
            == .web(URL(string: "http://localhost:5173")!))
        #expect(PreviewPlan.make(file: "/tmp/plot.png", folder: "/work") == .file(raw: "/tmp/plot.png", isFolder: false))
        #expect(PreviewPlan.make(file: "/tmp/out/", folder: "/work") == .file(raw: "/tmp/out/", isFolder: true))
        #expect(PreviewPlan.make(file: "  ", folder: nil) == nil)
    }

    @Test("a relative page is looked for in the chat's folder, and stays a page card while there is none")
    func relativePage() {
        #expect(PreviewPlan.make(file: "out/chart.html", folder: "/work/app")
            == .page(raw: "out/chart.html", path: "/work/app/out/chart.html"))
        #expect(PreviewPlan.make(file: "out/chart.html", folder: nil) == .page(raw: "out/chart.html", path: nil))
        #expect(PreviewPlan.make(file: "file:///tmp/my%20chart.html", folder: nil)
            == .page(raw: "/tmp/my chart.html", path: "/tmp/my chart.html"))
        #expect(PreviewPlan.make(file: "../x.html", folder: "/") == .page(raw: "../x.html", path: nil))
    }

    @Test("addresses on the host's own machine are told from the rest")
    func loopback() {
        #expect(PreviewPlan.isLoopback(URL(string: "http://localhost:3000")!))
        #expect(PreviewPlan.isLoopback(URL(string: "http://127.0.0.1:8080/x")!))
        #expect(PreviewPlan.isLoopback(URL(string: "http://[::1]:8080/x")!))
        #expect(!PreviewPlan.isLoopback(URL(string: "https://example.com")!))
        #expect(!PreviewPlan.isLoopback(URL(string: "http://192.168.1.5:3000")!))
    }

    // MARK: Cache

    @Test("a read page is kept for a minute and the cache is bounded")
    func cache() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        PreviewPageCache.store("<p>one</p>", profile: "work", path: "/tmp/cache-a.html", now: now)
        #expect(PreviewPageCache.text(profile: "work", path: "/tmp/cache-a.html", now: now.addingTimeInterval(30)) == "<p>one</p>")
        #expect(PreviewPageCache.text(profile: nil, path: "/tmp/cache-a.html", now: now.addingTimeInterval(30)) == nil)
        #expect(PreviewPageCache.text(profile: "work", path: "/tmp/cache-a.html", now: now.addingTimeInterval(61)) == nil)
        for index in 0..<40 { PreviewPageCache.store("x", profile: "p", path: "/tmp/bound-\(index).html", now: now) }
        let kept = (0..<40).filter { PreviewPageCache.text(profile: "p", path: "/tmp/bound-\($0).html", now: now) != nil }
        #expect(kept.count <= 16)
    }

    // MARK: Transcript

    private func reply(_ text: String, streaming: Bool = false) -> ChatRow {
        .assistant(AssistantMessage(id: "a", text: text, isStreaming: streaming))
    }

    @Test("a reply that is a directive is one block, the reply's start")
    func directiveOnly() {
        let entries = TranscriptEntry.entries(of: [reply("::preview{file=\"/tmp/a.html\"}")], replies: ReplyBlocks())
        #expect(entries.map(\.id) == ["a#0"])
        #expect(entries.map(\.isReplyStart) == [true])
        guard case let .block(_, _, block?, _, isLast) = entries[0].content, case .directive(let directive) = block else {
            Issue.record("expected a directive block")
            return
        }
        #expect(directive.previewFile == "/tmp/a.html" && isLast)
    }

    @Test("as the directive streams in, the first block settles at its first colon and no raw text is ever shown")
    func streamsSteadily() {
        let full = "Here is the chart:\n::preview{file=\"/tmp/a.html\" height=\"400\"}"
        let final = TranscriptEntry.entries(of: [reply(full, streaming: true)], replies: ReplyBlocks())
        let replies = ReplyBlocks()
        var shownRaw: [String] = []
        var previous: [TranscriptEntry] = []
        for end in full.indices {
            let text = String(full[...end])
            let entries = TranscriptEntry.entries(of: [reply(text, streaming: true)], replies: replies)
            for entry in entries {
                if case let .block(_, _, block?, _, _) = entry.content, case .paragraph(let value) = block, value.contains("::") {
                    shownRaw.append(value)
                }
            }
            if text.contains("::") {
                #expect(entries.first == final.first, "\(text)")
                #expect(entries.map(\.id) == final.map(\.id), "\(text)")
            }
            previous = entries
        }
        #expect(shownRaw.isEmpty, "raw directive text was shown: \(shownRaw)")
        #expect(previous.map(\.id) == ["a#0", "a#1"])
    }

    // MARK: Card

    private func host(_ root: some View, width: CGFloat = 390) throws -> (UIWindow, UIHostingController<AnyView>) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 700)
        let controller = UIHostingController(rootView: AnyView(root))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (window, controller)
    }

    /// The height of what `controller` shows, net of the safe area the test window adds to a hosted view's size.
    private func height(of controller: UIHostingController<AnyView>, width: CGFloat = 390) -> CGFloat {
        controller.view.layoutIfNeeded()
        let inset = controller.view.safeAreaInsets.top + controller.view.safeAreaInsets.bottom
        return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height - inset
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

    @Test("an HTML file's card is one size while it waits, loads, shows the page and when the file is gone")
    func cardSize() async throws {
        let dashboard = FakeDashboard()
        let path = "/tmp/preview-size-\(UUID().uuidString).html"
        dashboard.files.update {
            let html = "<html><head><title>Sales</title></head><body><h1>Q3</h1></body></html>"
            $0.texts[path] = FileText(path: path, text: html, byteSize: 80)
        }
        func view(path: String, streaming: Bool) -> some View {
            PreviewDirectiveView(file: path, pageHeight: 300, isStreaming: streaming, dashboard: dashboard, profile: nil)
        }
        var sizes: [CGFloat] = []

        // Waiting: the reply is still streaming, the file is not read.
        let (waitingWindow, waiting) = try host(view(path: path, streaming: true))
        await settle()
        sizes.append(height(of: waiting))
        #expect(dashboard.files.calls(prefix: "read-text").isEmpty, "a file a reply is still writing about is not read")
        waitingWindow.isHidden = true

        // Settled: read, then the page.
        let (pageWindow, page) = try host(view(path: path, streaming: false))
        sizes.append(height(of: page))
        #expect(await eventually(timeout: .seconds(5)) { !dashboard.files.calls(prefix: "read-text").isEmpty })
        await settle()
        sizes.append(height(of: page))
        pageWindow.isHidden = true

        // A file that is not there: the same box with the reason.
        let (goneWindow, gone) = try host(view(path: "/tmp/preview-missing-\(UUID().uuidString).html", streaming: false))
        sizes.append(height(of: gone))
        await settle()
        sizes.append(height(of: gone))
        goneWindow.isHidden = true

        #expect(Set(sizes).count == 1, "\(sizes)")
        #expect(abs((sizes.first ?? 0) - (52 + 300)) < 0.5, "\(sizes)")
    }

    @Test("a page read a moment ago is on screen in the first frame")
    func firstFrameFromCache() async throws {
        let dashboard = FakeDashboard()
        let path = "/tmp/preview-cached-\(UUID().uuidString).html"
        PreviewPageCache.store("<p>cached</p>", profile: nil, path: path)
        let (window, controller) = try host(
            PreviewDirectiveView(file: path, pageHeight: 280, isStreaming: false, dashboard: dashboard, profile: nil)
        )
        #expect(abs(height(of: controller) - (52 + 280)) < 0.5, "\(height(of: controller))")
        await settle()
        #expect(dashboard.files.calls(prefix: "read-text").isEmpty, "the copy was fresh")
        window.isHidden = true
    }

    @Test("a file that is not a page is the file chip, the same size whatever the file")
    func chipSize() async throws {
        let dashboard = FakeDashboard()
        var sizes: [CGFloat] = []
        for file in ["/tmp/plot.png", "/tmp/report.pdf", "/tmp/a-very-long-file-name-that-keeps-going-and-going-and-going.csv"] {
            let (window, controller) = try host(
                PreviewDirectiveView(file: file, pageHeight: 280, isStreaming: false, dashboard: dashboard, profile: nil)
            )
            sizes.append(height(of: controller))
            window.isHidden = true
        }
        #expect(Set(sizes).count == 1 && sizes[0] > 30 && sizes[0] < 80, "\(sizes)")
    }

    @Test("an address is a link card")
    func linkSize() throws {
        let (window, controller) = try host(
            PreviewDirectiveView(
                file: "http://localhost:5173/", pageHeight: 280, isStreaming: false, dashboard: FakeDashboard(), profile: nil
            )
        )
        let size = height(of: controller)
        #expect(size > 30 && size < 80, "\(size)")
        window.isHidden = true
    }

    @Test("the provider the chat hands the renderer draws a preview")
    func providerDraws() throws {
        let loader = MediaImageLoader(dashboard: FakeDashboard(), profile: "work")
        #expect(loader.profile == "work")
        let (window, controller) = try host(
            loader.mediaProvider.previewView(forFile: "/tmp/chart.html", pageHeight: 200, isStreaming: true)
        )
        #expect(abs(height(of: controller) - (52 + 200)) < 0.5, "\(height(of: controller))")
        window.isHidden = true
    }
}
