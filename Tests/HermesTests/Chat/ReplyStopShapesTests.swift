import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The whole chain, from a gateway event to the content offset: a hosted `ChatTranscriptView` over a real `ChatViewModel`
/// (fake gateway), fed the event shapes real models produce. After a send the end is followed until the top of the turn's
/// reply reaches the top of the screen; from there the view never moves again.
@MainActor
@Suite("Reply stop with real turn shapes", .serialized)
struct ReplyStopShapesTests {
    /// The stop: from the first sample that no longer follows, the reply's top sits 8 pt under the bar and stays there, and
    /// nothing follows again.
    private func expectStopped(_ rig: Rig, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let stop = rig.trace.firstIndex(where: { !$0.following }) else {
            #expect(Bool(false), "never stopped following: \(comment)", sourceLocation: sourceLocation)
            return
        }
        let after = rig.trace[stop...]
        for sample in after {
            #expect(!sample.following, "following again at \(sample.label): \(comment)", sourceLocation: sourceLocation)
            let top = sample.replyTop ?? -999
            #expect(top >= 6 && top <= 10, "the reply top is at \(top) at \(sample.label), not 8 pt under the bar: \(comment)", sourceLocation: sourceLocation)
        }
        #expect(!after.isEmpty, "never stopped: \(comment)", sourceLocation: sourceLocation)
    }

    private static func chunks(_ paragraphs: [String], size: Int = 90) -> [String] {
        let text = paragraphs.joined()
        var result: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            let end = text.index(index, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            result.append(String(text[index..<end]))
            index = end
        }
        return result
    }

    // MARK: Shapes

    private static let longReply = Rig.paragraphs(0, 40)

    private func run(
        _ name: String,
        target: ChatTarget? = nil,
        history: Int = 14,
        frames: Int = 2,
        foreign: Bool = false,
        configure: (ChatHarness) -> Void = { _ in },
        script: () -> [Step]
    ) async throws {
        let rig = try await Rig(history: history, target: target)
        defer { rig.close() }
        configure(rig.h)
        if foreign {
            // Another client sent it: no message of this device, only the gateway's events.
            rig.baseEventCount = rig.h.model.eventCount
        } else {
            await rig.send("Question")
        }
        await rig.settle()
        let steps = script()
        await rig.play(steps, frames: frames, label: name)
        expectStopped(rig, Comment(rawValue: name))
    }

    @Test("reasoning, four tools and one long reply (what the simulator mock streamed)")
    func reasoningToolsReply() async throws {
        try await run("s1") {
            var steps: [Step] = [.start, .reasoning("Let me think about how to do this. "), .reasoning("First the facts, then the tools.")]
            for index in 0..<4 { steps.append(.tool("echo \(index)")) }
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("no tools: reasoning and one long reply")
    func reasoningReply() async throws {
        try await run("s2") {
            var steps: [Step] = [.start, .reasoning("The user wants a long explanation. "), .reasoning("I will write it out in parts.")]
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("no reasoning, no tools: the reply alone")
    func replyAlone() async throws {
        try await run("s3") {
            var steps: [Step] = [.start]
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("commentary, a tool, commentary, tools, then the long answer (interleaved segments with interims)")
    func interleaved() async throws {
        try await run("s4") {
            let first = "Let me look at the repository first."
            let second = "The tests live in a separate folder, checking that next."
            var steps: [Step] = [.start, .reasoning("Planning the approach. ")]
            steps += [.text(first, segment: 0), .interim(first), .tool("ls"), .tool("cat README.md")]
            steps += [.text(second, segment: 1), .interim(second), .tool("ls tests")]
            steps += Self.chunks(Self.longReply).map { .text($0, segment: 2) }
            steps.append(.complete(first + "\n\n" + second + "\n\n" + Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a reply that starts with a short sentence and then a code block")
    func sentenceThenCode() async throws {
        try await run("s5") {
            let code = "```swift\n" + (0..<30).map { "let value\($0) = compute(\($0)) // step \($0)" }.joined(separator: "\n") + "\n```\n\n"
            let text = ["Here is the change:\n\n", code] + Rig.paragraphs(0, 30)
            var steps: [Step] = [.start, .reasoning("Thinking. ")]
            steps += Self.chunks(text).map { .text($0) }
            steps.append(.complete(text.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a reply that starts with a code block")
    func startsWithCode() async throws {
        try await run("s6") {
            let code = "```swift\n" + (0..<20).map { "let value\($0) = compute(\($0))" }.joined(separator: "\n") + "\n```\n\n"
            let text = [code] + Rig.paragraphs(0, 30)
            var steps: [Step] = [.start]
            steps += Self.chunks(text).map { .text($0) }
            steps.append(.complete(text.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a reply that starts with a heading and a table")
    func startsWithHeadingAndTable() async throws {
        try await run("s7") {
            let table = "| a | b | c |\n|---|---|---|\n" + (0..<12).map { "| \($0) | value \($0) | note \($0) |" }.joined(separator: "\n") + "\n\n"
            let text = ["## Summary\n\n", table] + Rig.paragraphs(0, 30)
            var steps: [Step] = [.start]
            steps += Self.chunks(text).map { .text($0) }
            steps.append(.complete(text.joined(), rowID: 100))
            return steps
        }
    }

    @Test("the whole reply arrives with message.complete (nothing was streamed)")
    func notStreamed() async throws {
        try await run("s8") {
            [.start, .reasoning("Thinking. "), .tool("echo"), .complete(Self.longReply.joined(), rowID: 100)]
        }
    }

    @Test("reasoning shown only in message.complete, text streamed")
    func reasoningInComplete() async throws {
        try await run("s9") {
            var steps: [Step] = [.start]
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100, reasoning: "I reasoned about it quietly."))
            return steps
        }
    }

    @Test("reasoning and tool calls hidden in Settings")
    func hiddenRows() async throws {
        try await run("s10", configure: { harness in
            harness.preferences.showReasoning = false
            harness.preferences.showToolActivity = false
        }, script: {
            var steps: [Step] = [.start, .reasoning("Thinking. ")]
            for index in 0..<4 { steps.append(.tool("echo \(index)")) }
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        })
    }

    @Test("deltas arrive before message.start")
    func deltaBeforeStart() async throws {
        try await run("s11") {
            var steps: [Step] = []
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("the first message of a new chat")
    func newChat() async throws {
        try await run("s12", target: .newChat(profile: nil), history: 0) {
            var steps: [Step] = [.start, .reasoning("Thinking. ")]
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("many deltas per flush and no frame between flushes")
    func burstyDeltas() async throws {
        try await run("s13", frames: 0) {
            var steps: [Step] = [.start, .reasoning("Thinking. ")]
            for index in 0..<4 { steps.append(.tool("echo \(index)")) }
            let pieces = Self.chunks(Self.longReply, size: 40)
            var index = 0
            while index < pieces.count {
                steps.append(.burst(Array(pieces[index..<min(pieces.count, index + 12)])))
                index += 12
            }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a turn another client sent: tools, then a long reply, stops at the reply's top")
    func foreignTools() async throws {
        try await run("f1", foreign: true) {
            var steps: [Step] = [.start, .reasoning("Let me think about how to do this. ")]
            for index in 0..<4 { steps.append(.tool("echo \(index)")) }
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a turn another client sent, with commentary before the tools: the commentary is the reply start")
    func foreignInterleaved() async throws {
        try await run("f2", foreign: true) {
            let first = "Let me look at the repository first."
            var steps: [Step] = [.start, .text(first, segment: 0), .interim(first), .tool("ls"), .tool("cat README.md")]
            steps += Self.chunks(Self.longReply).map { .text($0, segment: 1) }
            steps.append(.complete(first + "\n\n" + Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    @Test("a turn another client sent into a chat with one earlier turn")
    func foreignInShortChat() async throws {
        try await run("f3", history: 1, foreign: true) {
            var steps: [Step] = [.start]
            steps += Self.chunks(Self.longReply).map { .text($0) }
            steps.append(.complete(Self.longReply.joined(), rowID: 100))
            return steps
        }
    }

    // MARK: Fuzz

    struct Lcg {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }

        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func chance(_ percent: Int) -> Bool { int(1...100) <= percent }
    }

    private static func markdown(_ random: inout Lcg, blocks: Int) -> String {
        var text = ""
        for index in 0..<blocks {
            switch random.int(0...9) {
            case 0: text += "## Heading \(index)\n\n"
            case 1: text += "- item one of \(index)\n- item two that is a little longer so it wraps on a phone\n- item three\n\n"
            case 2: text += "```swift\n" + (0..<random.int(2...14)).map { "let v\($0) = f(\($0))" }.joined(separator: "\n") + "\n```\n\n"
            case 3: text += "| a | b |\n|---|---|\n" + (0..<random.int(1...6)).map { "| \($0) | v\($0) |" }.joined(separator: "\n") + "\n\n"
            case 4: text += "> A quoted remark number \(index) that runs over more than one line on a phone screen.\n\n"
            default: text += Rig.paragraphs(index, 1).joined()
            }
        }
        return text
    }

    private static func pieces(_ text: String, _ random: inout Lcg, maxSize: Int) -> [String] {
        var result: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            let size = random.int(1...maxSize)
            let end = text.index(index, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            result.append(String(text[index..<end]))
            index = end
        }
        return result
    }

    @Test("random turn shapes, pacing, insets and settings: the stop always lands and stays", arguments: [1, 5, 9, 14, 17, 23])
    func fuzz(seed: Int) async throws {
        var random = Lcg(state: UInt64(seed) &* 7919)
        let history = [0, 1, 3, 14, 60][random.int(0...4)]
        let hidden = random.chance(25)
        let rig = try await Rig(history: history, target: history == 0 ? .newChat(profile: nil) : nil)
        defer { rig.close() }
        if hidden {
            rig.h.preferences.showReasoning = false
            rig.h.preferences.showToolActivity = false
        }
        let keyboard = random.chance(50)
        if keyboard { rig.bars.bottom = 380 }
        await rig.send("Question")
        if random.chance(70) { await rig.settle() }

        var steps: [Step] = []
        if random.chance(85) { steps.append(.start) }
        let rounds = random.int(0...3)
        var segment = 0
        for round in 0..<rounds {
            if random.chance(60) {
                let reasoning = String(repeating: "Considering the options carefully. ", count: random.int(1...20))
                for piece in Self.pieces(reasoning, &random, maxSize: 30) { steps.append(.reasoning(piece)) }
            }
            if random.chance(50) {
                let comment = "Let me look into part \(round) first."
                for piece in Self.pieces(comment, &random, maxSize: 10) { steps.append(.text(piece, segment: segment)) }
                steps.append(.interim(comment))
                segment += 1
            }
            for tool in 0..<random.int(1...4) { steps.append(.tool("echo \(round)-\(tool)")) }
        }
        if random.chance(30) {
            let reasoning = String(repeating: "Now writing the answer. ", count: random.int(1...10))
            for piece in Self.pieces(reasoning, &random, maxSize: 30) { steps.append(.reasoning(piece)) }
        }
        let answer = Self.markdown(&random, blocks: random.int(14...45))
        let streamed = random.chance(90)
        if streamed {
            let size = [4, 12, 40, 120][random.int(0...3)]
            let all = Self.pieces(answer, &random, maxSize: size)
            var index = 0
            while index < all.count {
                let burst = random.int(1...8)
                steps.append(.burst(Array(all[index..<min(all.count, index + burst)]), segment: segment))
                index += burst
            }
        }
        steps.append(.complete(answer, rowID: random.chance(80) ? 100 : nil, reasoning: random.chance(15) ? "Quiet reasoning." : nil))

        let frames = random.int(0...3)
        await rig.play(steps, frames: frames, label: "fz\(seed)")
        expectStopped(rig, Comment(rawValue: "seed \(seed)"))
    }

    @Test("the bottom bar grows and shrinks at random moments of a turn: the stop still lands and nothing follows again", arguments: [3, 8])
    func insetChanges(run: Int) async throws {
        var dice = Lcg(state: UInt64(run) &* 104729)
        let rig = try await Rig(history: 14)
        defer { rig.close() }
        rig.bars.bottom = 380
        await rig.send("Question")
        await rig.settle()
        var steps: [Step] = [.start, .reasoning("Thinking about it. ")]
        for index in 0..<3 { steps.append(.tool("echo \(index)")) }
        let answer = Self.longReply.joined()
        for piece in Self.pieces(answer, &dice, maxSize: 30) { steps.append(.text(piece)) }
        steps.append(.complete(answer, rowID: 100))
        var changes: [Int: CGFloat] = [:]
        var bottom: CGFloat = 380
        for _ in 0..<dice.int(2...6) {
            bottom = bottom > 200 ? 80 : 380
            changes[dice.int(0...(steps.count - 1))] = bottom
        }
        await rig.play(steps, frames: 2, label: "kb\(run)", insetAt: changes)
        guard let stop = rig.trace.firstIndex(where: { !$0.following }) else {
            Issue.record("never stopped, run \(run)")
            return
        }
        for sample in rig.trace[stop...] {
            #expect(!sample.following, "following again at \(sample.label), run \(run)")
            #expect((sample.replyTop ?? -999) >= 6, "the reply top went above the bar at \(sample.label), run \(run): \(sample.replyTop ?? -999)")
        }
    }
}

extension ReplyStopShapesTests {
    // MARK: Rig

    /// What the top and the bottom bars of a chat screen leave of the window.
    @MainActor
    @Observable
    final class Bars {
        var bottom: CGFloat = 80
    }

    private struct Screen: View {
        let model: ChatViewModel
        let bars: Bars

        var body: some View {
            ChatTranscriptView(model: model)
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 56) }
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bars.bottom) }
        }
    }

    struct Sample {
        var label: String
        var offset: CGFloat
        var distance: CGFloat
        var replyTop: CGFloat?
        var following: Bool
    }

    enum Step {
        case start
        case reasoning(String)
        case tool(String)
        case text(String, segment: Int = 0)
        case interim(String)
        case complete(String, rowID: Int? = nil, reasoning: String? = nil)
        /// Several deltas of a streaming reply as the gateway coalesces them: `chunks` pieces, one flush.
        case burst([String], segment: Int = 0)
    }

    @MainActor
    final class Rig {
        let h: ChatHarness
        var window: UIWindow!
        var seq = 1000
        var offsets: [Int: Int] = [:]
        var runtimeID = "rt-s1"
        var emitted = 0
        var trace: [Sample] = []
        var toolCounter = 0
        let bars = Bars()

        init(history turns: Int = 14, target: ChatTarget? = nil) async throws {
            var rows: [RawMessage] = []
            for index in 0..<turns {
                rows.append(RawMessage(rowID: index * 2 + 1, role: .user, content: "Question \(index)", timestamp: Date(timeIntervalSince1970: Double(index * 2))))
                rows.append(RawMessage(
                    rowID: index * 2 + 2, role: .assistant, content: Self.paragraphs(0, 3, tag: "old\(index)").joined(),
                    timestamp: Date(timeIntervalSince1970: Double(index * 2 + 1))
                ))
            }
            h = ChatHarness(target: target ?? .session(Fixture.summary()), history: rows)
            await h.start()
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = UIHostingController(rootView: Screen(model: h.model, bars: bars))
            window.makeKeyAndVisible()
            if turns > 0 {
                #expect(await eventually(timeout: .seconds(20)) { self.collection?.visibleCells.isEmpty == false }, "no cells")
            } else {
                _ = await eventually(timeout: .seconds(5)) { self.collection != nil }
            }
            await settle()
        }

        static func paragraphs(_ from: Int, _ count: Int, tag: String = "p") -> [String] {
            (from..<(from + count)).map { index in
                "Paragraph \(tag)\(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description.\n\n"
            }
        }

        var collection: TranscriptCollectionView? {
            func find(_ view: UIView) -> TranscriptCollectionView? {
                if let collection = view as? TranscriptCollectionView { return collection }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            return window.flatMap(find)
        }

        var controller: TranscriptViewController { collection!.delegate as! TranscriptViewController } // swiftlint:disable:this force_cast

        var distance: CGFloat {
            let view = collection!
            return view.contentSize.height + view.adjustedContentInset.bottom - (view.contentOffset.y + view.bounds.height)
        }

        func settle(timeout: Duration = .seconds(5)) async {
            let deadline = ContinuousClock.now + timeout
            var last: (CGFloat, CGFloat)?
            var stable = 0
            while ContinuousClock.now < deadline, stable < 3 {
                try? await Task.sleep(for: .milliseconds(30))
                window.layoutIfNeeded()
                let now = (collection!.contentSize.height, collection!.contentOffset.y)
                stable = last.map { $0 == now } == true ? stable + 1 : 0
                last = now
            }
        }

        // MARK: Events

        func emit(_ kind: GatewayEvent.Kind, offset: Int? = nil) {
            seq += 1
            emitted += 1
            h.gateway.emit(GatewayEvent(sessionID: runtimeID, seq: seq, kind: kind, offset: offset))
        }

        var baseEventCount = 0

        /// Hands the events to the model and applies them as one batch.
        func flush() async {
            _ = await eventually(timeout: .seconds(2)) { self.h.model.eventCount >= self.baseEventCount + self.emitted }
            h.model.flush()
        }

        func send(_ text: String) async {
            baseEventCount = h.model.eventCount
            h.model.composer.draft = text
            h.model.send()
            _ = await h.waitForCall("submit(")
            if let id = h.model.runtime?.runtimeID { runtimeID = id }
        }

        /// One gateway frame of the script.
        func apply(_ step: Step) {
            switch step {
            case .start:
                emit(.messageStart(turnID: "t1"))
            case let .reasoning(text):
                emit(.reasoningDelta(text: text))
            case let .tool(command):
                toolCounter += 1
                let id = "call-\(toolCounter)"
                emit(.toolStart(ToolStart(toolID: id, name: "terminal", context: command, args: .object(["command": .string(command)]))))
                emit(.toolComplete(ToolCompletion(
                    toolID: id, name: "terminal", duration: 0.2, result: .object(["exit_code": .number(0), "output": .string("ok")])
                )))
            case let .text(text, segment):
                delta(text, segment: segment)
            case let .interim(text):
                emit(.messageInterim(text: text))
            case let .complete(text, rowID, reasoning):
                emit(.messageComplete(MessageCompletion(text: text, status: .complete, reasoning: reasoning, finalAssistantRowID: rowID)))
            case let .burst(pieces, segment):
                for piece in pieces { delta(piece, segment: segment) }
            }
        }

        private func delta(_ text: String, segment: Int) {
            let used = offsets[segment] ?? 0
            emit(.messageDelta(text: text, segment: segment, turnID: "t1"), offset: used)
            offsets[segment] = used + text.utf16.count
        }

        /// Plays `steps`, flushing and letting `frames` display frames pass after each one.
        func play(_ steps: [Step], frames: Int = 2, label: String, insetAt: [Int: CGFloat] = [:]) async {
            for (index, step) in steps.enumerated() {
                if let bottom = insetAt[index] { bars.bottom = bottom }
                apply(step)
                await flush()
                for _ in 0..<frames {
                    try? await Task.sleep(for: .milliseconds(20))
                    window.layoutIfNeeded()
                }
                record("\(label)#\(index)")
            }
        }

        // MARK: Measuring

        var replyStartID: String? { h.model.presentation.replyStartEntryID }

        func replyTop() -> CGFloat? {
            guard let id = replyStartID, let frame = controller.layout.frame(of: id),
                  let gap = h.model.entries.first(where: { $0.id == id })?.gap
            else { return nil }
            let view = collection!
            return frame.minY + gap - view.contentOffset.y - view.adjustedContentInset.top
        }

        func record(_ label: String) {
            let view = collection!
            let sample = Sample(
                label: label, offset: view.contentOffset.y, distance: distance, replyTop: replyTop(),
                following: controller.state.isFollowing
            )
            trace.append(sample)
        }

        func close() {
            h.stop()
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }
}
