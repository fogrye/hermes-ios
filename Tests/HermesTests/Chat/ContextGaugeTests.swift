import HermesCore
import Observation
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The chat header's context gauge holds its slot from the first frame: a bare ring without a reading, filled in place when
/// the reading arrives; in both states it is a live button (it opens the Context sheet, which says what is known) and the bar
/// (the title's slot, the gauge's platter) is the same size.
@MainActor
struct ContextGaugeTests {
    @MainActor @Observable
    final class Reading {
        var meter: ContextMeter?
        var opened = 0
        init(_ meter: ContextMeter? = nil) { self.meter = meter }
    }

    private static let meter = ContextMeter(used: 13_000, max: 256_000, percent: 5, isEstimate: true)
    private static let longTitle = String(repeating: "A very long chat title that certainly overflows ", count: 4)

    private func mounted(_ reading: Reading) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack {
                Color.clear
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) { Text(Self.longTitle).lineLimit(1) }
                        ToolbarItem(placement: .topBarTrailing) {
                            ContextGaugeButton(meter: reading.meter) { reading.opened += 1 }
                        }
                    }
                    .fitsTitleView()
            }
        )
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private static func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    /// The gauge's platter in the bar: the glass view that carries the trailing item (`GlassInteractionView` on iOS 27, a
    /// `PlatterView` on iOS 26).
    private func platter(in window: UIWindow) -> CGRect? {
        guard let bar = Self.views(in: window).first(where: { $0 is UINavigationBar }) else { return nil }
        let all = Self.views(in: bar)
        func trailing(_ matches: (String) -> Bool) -> CGRect? {
            all.filter { matches(String(describing: type(of: $0))) }
                .map { $0.convert($0.bounds, to: window) }
                .first { $0.minX > window.bounds.midX && $0.width > 0 }
        }
        return trailing { $0.contains("GlassInteractionView") } ?? trailing { $0 == "PlatterView" }
    }

    private func titleView(in window: UIWindow) -> UIView? {
        guard let root = window.rootViewController else { return nil }
        func controllers(_ controller: UIViewController) -> [UIViewController] {
            [controller] + controller.children.flatMap { controllers($0) }
        }
        return controllers(root).compactMap { $0.navigationItem.titleView }.first
    }

    private func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(700))
        window.layoutIfNeeded()
    }

    @Test func theRingIsTheSameSizeWithAndWithoutAReading() {
        func size(_ meter: ContextMeter?) -> CGSize {
            UIHostingController(rootView: ContextGauge(meter: meter)).sizeThatFits(in: CGSize(width: 100, height: 100))
        }
        #expect(size(nil) == size(Self.meter))
        #expect(size(nil) == CGSize(width: ContextGauge.side, height: ContextGauge.side))
    }

    @Test func theBarIsTheSameSizeBeforeAndAfterTheReadingArrives() async throws {
        let reading = Reading()
        let window = try mounted(reading)
        defer { window.isHidden = true }
        try await settle(window)
        let platter = try #require(platter(in: window), "the bar never showed the gauge's platter")
        let title = try #require(titleView(in: window)).frame
        #expect(platter.width > 0 && title.width > 0)
        reading.meter = Self.meter
        try await settle(window)
        #expect(self.platter(in: window) == platter, "the gauge's platter moved or changed size when the reading arrived")
        #expect(titleView(in: window)?.frame == title, "the title's slot changed when the reading arrived")
    }

    /// A bar with two trailing items (the first one `gauge`, then a "…" menu) and a short title; returns its trailing platter.
    private func pairPlatter<Gauge: View>(@ViewBuilder _ gauge: () -> Gauge) async throws -> CGRect {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let first = gauge()
        window.rootViewController = UIHostingController(
            rootView: NavigationStack {
                Color.clear
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) { Text("Title") }
                        ToolbarItem(placement: .topBarTrailing) { first }
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu { Button("One") {} } label: { Image(systemName: "ellipsis") }
                        }
                    }
            }
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await settle(window)
        return try #require(platter(in: window), "the bar never showed the trailing platter")
    }

    /// The gauge's item had a 44 pt frame and the platter of gauge and "…" was 120 pt wide. A stock two-item group is 98 pt
    /// with the ring as a plain label and 102 pt with an SF Symbol in its place (measured on 26.5 and 27.2). Now it is 98: the
    /// same height, and no wider than the stock group with the symbol.
    @Test func theGaugeAndMenuPlatterIsNoWiderThanAStockTwoItemGroup() async throws {
        let ours = try await pairPlatter { ContextGaugeButton(meter: nil) {} }
        let stock = try await pairPlatter {
            Button { } label: { Image(systemName: "gauge.with.dots.needle.33percent") }.accessibilityLabel("Gauge")
        }
        #expect(ours.height == stock.height, "platter height \(ours.height) against \(stock.height)")
        #expect(ours.width <= stock.width, "platter width \(ours.width) against a stock two-item group's \(stock.width)")
    }

    /// What the button's style sees: whether the button is enabled in its environment, and the way to press it.
    @MainActor
    final class Probe {
        var isEnabled: Bool?
        var press: (() -> Void)?
    }

    private struct ProbeStyle: PrimitiveButtonStyle {
        let probe: Probe

        func makeBody(configuration: Configuration) -> some View {
            ProbeBody(probe: probe, configuration: configuration)
        }
    }

    private struct ProbeBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let probe: Probe
        let configuration: PrimitiveButtonStyleConfiguration

        var body: some View {
            configuration.label.onAppear {
                probe.isEnabled = isEnabled
                probe.press = { configuration.trigger() }
            }
        }
    }

    @Test func theGaugeIsALiveButtonWithAndWithoutAReading() async throws {
        for meter in [nil, Self.meter] {
            let state = meter == nil ? "without" : "with"
            let probe = Probe()
            var opened = 0
            let controller = UIHostingController(
                rootView: ContextGaugeButton(meter: meter) { opened += 1 }.buttonStyle(ProbeStyle(probe: probe))
            )
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 200)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            #expect(await eventually(timeout: .seconds(5)) { window.layoutIfNeeded(); return probe.press != nil })
            #expect(probe.isEnabled == true, "the gauge is disabled \(state) a reading")
            probe.press?()
            #expect(opened == 1, "pressing the gauge \(state) a reading did not open the sheet")
        }
    }
}
