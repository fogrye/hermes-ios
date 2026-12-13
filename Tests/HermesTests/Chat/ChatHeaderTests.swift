import Observation
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The chat header's second line: the state words and when they show, and that the header never moves with them.
@MainActor
struct ChatHeaderTests {
    // MARK: State → line

    @Test func anIdleChatHasNoSecondLine() {
        let state = ChatHeaderState.of(awaitingInput: false, running: false, since: nil, connection: nil)
        #expect(state == .idle)
        #expect(state.line == nil)
        #expect(!state.showsLine)
    }

    @Test func aRunningTurnSaysWorkingAndCountsFromTheTurnsStart() {
        let began = Date(timeIntervalSince1970: 1_800_000_000)
        let state = ChatHeaderState.of(awaitingInput: false, running: true, since: began, connection: nil)
        #expect(state == .working(since: began))
        #expect(state.line == "Working")
        #expect(state.showsLine)
        #expect(ChatHeaderState.of(awaitingInput: false, running: true, since: nil, connection: nil) == .working(since: nil))
    }

    @Test func agentsRunningAfterTheTurnSayHowManyAndAWorkingTurnWins() {
        let idle = ChatHeaderState.of(awaitingInput: false, running: false, since: nil, connection: nil, agents: 2)
        #expect(idle == .agents(2) && idle.line == "hermes · 2 agents working")
        #expect(ChatHeaderState.agents(1).line == "hermes · 1 agent working")
        #expect(ChatHeaderState.of(awaitingInput: false, running: true, since: nil, connection: nil, agents: 2) == .working(since: nil))
        #expect(ChatHeaderState.of(awaitingInput: false, running: false, since: nil, connection: .waitingForNetwork, agents: 2) == .offline)
    }

    @Test func aQuestionForTheUserWinsOverARunningTurn() {
        for running in [false, true] {
            let state = ChatHeaderState.of(awaitingInput: true, running: running, since: nil, connection: nil)
            #expect(state == .waiting)
            #expect(state.line == "Waiting for you")
        }
    }

    @Test func aLostConnectionWinsOverEverythingElse() {
        for (awaiting, running) in [(false, false), (true, false), (false, true), (true, true)] {
            let of = { (connection: ConnectionStatus.Display) in
                ChatHeaderState.of(awaitingInput: awaiting, running: running, since: nil, connection: connection)
            }
            #expect(of(.connecting) == .connecting)
            #expect(of(.waitingForNetwork) == .offline)
            #expect(of(.signInRequired) == .signInRequired)
        }
        #expect(ChatHeaderState.connecting.line == "Connecting…")
        #expect(ChatHeaderState.offline.line == "Offline")
        #expect(ChatHeaderState.signInRequired.line == "Sign-in required")
    }

    @Test func everyLineIsAmongTheSamplesTheHeaderReservesRoomFor() {
        let all: [ChatHeaderState] = [.working(since: nil), .waiting, .connecting, .offline, .signInRequired, .paused, .disbanded]
        for state in all {
            let line = state.line ?? ""
            let covered = ChatHeaderState.samples.contains { !line.isEmpty && $0.hasPrefix(line) }
            #expect(covered, "no sample reserves the width of '\(line)'")
        }
    }

    // MARK: Hosted

    @MainActor @Observable
    final class Box {
        var state: ChatHeaderState
        var title: String
        var chevron = false
        init(_ state: ChatHeaderState, title: String = "Notes", chevron: Bool = false) {
            self.state = state
            self.title = title
            self.chevron = chevron
        }
    }

    private struct Probe: View {
        let box: Box
        var body: some View {
            ChatHeaderView(title: box.title, state: box.state, agentName: "Hermes", showsChevron: box.chevron, titleAction: nil) { size in
                Color(red: 1, green: 0, blue: 1).frame(width: size, height: size)
            }
        }
    }

    private func mounted(_ box: Box, width: CGFloat = 402, category: UIContentSizeCategory? = nil) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 300)
        window.overrideUserInterfaceStyle = .light
        let host = UIHostingController(
            rootView: NavigationStack {
                Color.white
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .principal) { Probe(box: box) } }
                    .fitsTitleView()
            }
        )
        if let category { host.traitOverrides.preferredContentSizeCategory = category }
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func titleView(in window: UIWindow) -> UIView? {
        guard let root = window.rootViewController else { return nil }
        func controllers(_ controller: UIViewController) -> [UIViewController] {
            [controller] + controller.children.flatMap { controllers($0) }
        }
        return controllers(root).compactMap { $0.navigationItem.titleView }.first
    }

    /// Where the pieces of the header are, in points inside the title view: the avatar (the magenta square), the title (the
    /// dark text) and the line under them (anything else that is drawn below the avatar).
    struct Layout {
        var view: CGRect
        var avatar: CGRect?
        var title: CGRect?
        var line: CGRect?

        /// The same picture inside a title view of the same size (the view's place in the window is not compared: UIKit
        /// places it in its own layout pass), to within a rounding step.
        func matches(_ other: Self, line includesLine: Bool = true) -> Bool {
            func close(_ a: CGRect?, _ b: CGRect?) -> Bool {
                guard let a, let b else { return a == nil && b == nil }
                let near = { (x: CGFloat, y: CGFloat) in abs(x - y) <= 0.6 }
                return near(a.minX, b.minX) && near(a.minY, b.minY) && near(a.maxX, b.maxX) && near(a.maxY, b.maxY)
            }
            return view.size == other.view.size && close(avatar, other.avatar) && close(title, other.title)
                && (!includesLine || close(line, other.line))
        }
    }

    private func layout(in window: UIWindow) throws -> Layout {
        let view = try #require(titleView(in: window))
        let bounds = view.bounds
        let scale: CGFloat = 2
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let cgImage = image.cgImage,
                  let context = CGContext(
                      data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn, "could not read the header's pixels")
        var avatar: CGRect?, title: CGRect?, line: CGRect?
        func grow(_ box: inout CGRect?, _ x: Int, _ y: Int) {
            let point = CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale)
            box = box.map { $0.union(point) } ?? point
        }
        // The avatar is magenta (anti-aliased edges too); the title is dark grey; the lines are blue, yellow or grey.
        func isAvatar(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 150 && b > 150 && min(r, b) - g > 20 }
        // The avatar first: the line is whatever is drawn below it.
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                if isAvatar(Int(pixels[p]), Int(pixels[p + 1]), Int(pixels[p + 2])) { grow(&avatar, x, y) }
            }
        }
        let below = avatar.map { $0.maxY } ?? 0
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                let (r, g, b) = (Int(pixels[p]), Int(pixels[p + 1]), Int(pixels[p + 2]))
                if isAvatar(r, g, b) || (r >= 225 && g >= 225 && b >= 225) { continue }
                if CGFloat(y) / scale >= below { grow(&line, x, y) } else if r < 90, g < 90, b < 90 { grow(&title, x, y) }
            }
        }
        return Layout(view: view.convert(bounds, to: window), avatar: avatar, title: title, line: line)
    }

    private func settle(_ window: UIWindow, _ seconds: Double = 0.8) async throws {
        try await Task.sleep(for: .seconds(seconds))
        window.layoutIfNeeded()
    }

    private static let states: [ChatHeaderState] = [
        .idle, .working(since: nil), .working(since: Date().addingTimeInterval(-42)), .waiting, .connecting, .offline,
        .signInRequired,
    ]

    /// The header's own size, and with it the title view's place in the bar, is the same in every state.
    @Test func theTitleViewIsTheSameSizeAndPlaceInEveryState() async throws {
        let box = Box(.idle)
        let window = try mounted(box)
        defer { window.isHidden = true }
        try await settle(window)
        let reference = try layout(in: window).view
        #expect(reference.width > 0 && reference.height > 0)
        for state in Self.states {
            box.state = state
            try await settle(window)
            #expect(try layout(in: window).view.size == reference.size, "the title view changed size in \(state)")
        }
    }

    /// The avatar and the title keep their place across the states horizontally; vertically they sit centred while idle and
    /// both move up by the same amount when a line joins them, which is centred under the two.
    @Test func theAvatarAndTheTitleOnlyMoveUpWhenALineJoinsThem() async throws {
        let box = Box(.idle)
        let window = try mounted(box)
        defer { window.isHidden = true }
        try await settle(window)
        let idle = try layout(in: window)
        let avatar = try #require(idle.avatar)
        let title = try #require(idle.title)
        #expect(idle.line == nil, "an idle chat draws no second line")
        #expect(abs(avatar.midY - idle.view.height / 2) <= 1, "the idle row is not centred in the title view")
        #expect(abs(title.midY - avatar.midY) <= 3, "the idle title is not on the avatar's centre line")
        for state in Self.states.dropFirst() {
            box.state = state
            try await settle(window)
            let now = try layout(in: window)
            let movedAvatar = try #require(now.avatar)
            let movedTitle = try #require(now.title)
            #expect(abs(movedAvatar.minX - avatar.minX) <= 0.6 && abs(movedAvatar.width - avatar.width) <= 0.6, "the avatar moved sideways in \(state)")
            #expect(abs(movedTitle.minX - title.minX) <= 0.6 && abs(movedTitle.width - title.width) <= 0.6, "the title moved sideways in \(state)")
            #expect(movedAvatar.minY < avatar.minY - 2, "the row did not make room for the line in \(state)")
            #expect(abs((movedTitle.minY - title.minY) - (movedAvatar.minY - avatar.minY)) <= 1, "the avatar and the title moved apart in \(state)")
            let line = try #require(now.line, "no line drawn in \(state)")
            #expect(line.minY >= movedAvatar.maxY, "the line is not under the row in \(state)")
            #expect(line.maxY <= now.view.height + 0.5, "the line is cut off in \(state)")
            let rowCentre = (min(movedAvatar.minX, movedTitle.minX) + max(movedAvatar.maxX, movedTitle.maxX)) / 2
            // A running turn whose start is not known yet keeps the timer's slot free: its words are not centred.
            if state != .working(since: nil) {
                #expect(abs(line.midX - rowCentre) <= 8, "the line is not centred under the row in \(state): \(line.midX) vs \(rowCentre)")
            }
        }
        // Back to idle: everything is where it was.
        box.state = .idle
        try await settle(window)
        #expect(try layout(in: window).matches(idle), "idle again is not where it was")
    }

    /// A state that is known when the screen opens is there from the first frame: nothing animates into place.
    @Test func aStateKnownAtOpenIsInPlaceFromTheFirstFrame() async throws {
        for state in Self.states.dropFirst() {
            let box = Box(state)
            let window = try mounted(box)
            defer { window.isHidden = true }
            let first = try layout(in: window)
            try await settle(window)
            let settled = try layout(in: window)
            // The working dot's halo pulses (its pixels differ from frame to frame); the rest must be in place.
            #expect(first.matches(settled, line: !state.isWorking), "the header was not in place on its first frame in \(state)")
        }
    }

    /// A long title and a short one, with the longest line: the title view is as wide as the bar lets it be, and it is
    /// centred in the bar.
    @Test func theHeaderIsCentredInTheBarForAShortAndALongTitle() async throws {
        for title in ["Hi", String(repeating: "A very long chat title that certainly overflows ", count: 4)] {
            for state in [ChatHeaderState.idle, .waiting] {
                let box = Box(state, title: title)
                let window = try mounted(box)
                defer { window.isHidden = true }
                try await settle(window, 0.4)
                let view = try layout(in: window).view
                #expect(view.width <= window.bounds.width, "the title view is wider than the screen")
                if title.count < 10 {
                    #expect(abs(view.midX - window.bounds.midX) <= 1, "the short title's view is not centred in the bar")
                }
            }
        }
    }

    /// Whatever the script, the title is as wide in every state: the working line arriving must not change the width the title
    /// is laid out in (an Arabic title was 153 pt idle and 163 pt with the line). With the chevron and at the largest text size
    /// the text stays inside its view and the chevron after it.
    @Test func theTitleKeepsItsWidthInEveryStateForEveryScript() async throws {
        let titles = [
            "عنوان طويل جدا باللغة العربية لاختبار الاتجاه",
            "A very long title that goes on and on and on past any sensible width of a navigation bar",
            "Short",
        ]
        // One after the other (parameterized cases would run at the same time, with several windows on screen).
        for title in titles {
            for largest in [false, true] {
                let box = Box(.idle, title: title, chevron: true)
                let window = try mounted(box, category: largest ? .accessibilityExtraExtraExtraLarge : nil)
                defer { window.isHidden = true }
                try await settle(window)
                let idle = try layout(in: window)
                let idleTitle = try #require(idle.title)
                #expect(idleTitle.maxX <= idle.view.width + 0.5 && idleTitle.minX >= -0.5, "the title leaves its view when idle: \(title.prefix(12)), largest \(largest)")
                for state in [ChatHeaderState.working(since: Date().addingTimeInterval(-42)), .waiting, .offline] {
                    box.state = state
                    try await settle(window)
                    let now = try layout(in: window)
                    let nowTitle = try #require(now.title)
                    let what = "\(title.prefix(12)), largest \(largest), \(state)"
                    #expect(now.view.size == idle.view.size, "the title view changed size: \(what)")
                    // The width is read off drawn pixels (the faded end of a cut title is anti-aliased): a step or two is the
                    // measuring, the defect was 9 to 10 pt.
                    #expect(abs(nowTitle.width - idleTitle.width) <= 2.5, "the title is \(nowTitle.width) pt wide, was \(idleTitle.width) idle: \(what)")
                    #expect(abs(nowTitle.minX - idleTitle.minX) <= 2.5, "the title moved sideways: \(what)")
                }
            }
        }
    }
}
