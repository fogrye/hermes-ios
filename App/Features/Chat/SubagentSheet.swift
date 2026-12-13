import HermesCore
import SwiftUI

/// One delegate agent in a large sheet: status, goal, its live activity, and (while it runs and Hermes knows its id) a
/// composer that steers it and a Stop pill. It reads the board, so it follows the agent as events arrive.
struct SubagentSheet: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss

    private var group: SubagentGroup? {
        guard let id = model.controls.openedAgentID else { return nil }
        return model.controls.agents.groups.first { $0.agents.contains { $0.id == id } }
    }

    private var agent: DelegateAgent? {
        guard let id = model.controls.openedAgentID else { return nil }
        return group?.agents.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let agent, let group {
                    SubagentDetail(agent: agent, count: group.count, model: model)
                } else {
                    Color.clear
                }
            }
            .background(Theme.ground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark").font(.system(size: 16, weight: .bold))
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.ink)
                    .accessibilityLabel("Done")
                    .accessibilityIdentifier("agent.done")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("agent.sheet")
    }

    private var title: String {
        guard let agent, let group else { return "" }
        return String(localized: "Agent \(agent.taskIndex + 1) of \(group.count)")
    }
}

private struct SubagentDetail: View {
    let agent: DelegateAgent
    let count: Int
    let model: ChatViewModel

    @State private var following = true
    @State private var atBottom = true

    private var lines: [DelegateAgent.Line] { agent.stream.filter { $0.kind != .summary } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if !lines.isEmpty || agent.status.isActive { activity }
                    footer
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .accessibilityIdentifier("agent.detail")
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40
            } action: { _, near in
                atBottom = near
            }
            .onScrollPhaseChange { _, phase in
                if phase == .idle { following = atBottom }
            }
            .onChange(of: lines.last?.id) {
                guard following else { return }
                withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if agent.isSteerable { SubagentSteerBar(agent: agent, model: model) }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusLine
            Text(agent.goal.isEmpty ? String(localized: "Agent \(agent.taskIndex + 1) of \(count)") : agent.goal)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agent.goal")
            Text(agent.model.map { "\($0) · spawned by Hermes" } ?? String(localized: "Spawned by Hermes"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.ink3)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            SubagentMark(status: agent.status, size: agent.status == .running ? 14 : 18)
            Text(Self.word(agent.status)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Self.color(agent.status))
            if let start = agent.startedAt {
                if let end = agent.finishedAt {
                    Text(ChatFormat.elapsed(end.timeIntervalSince(start)))
                        .font(.system(size: 12, design: .monospaced)).monospacedDigit().foregroundStyle(Theme.ink3)
                } else if agent.status == .running {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text(ChatFormat.clock(context.date.timeIntervalSince(start)))
                            .font(.system(size: 12, design: .monospaced)).monospacedDigit().foregroundStyle(Theme.working)
                    }
                }
            }
        }
        .frame(minHeight: 18)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent.status")
    }

    static func word(_ status: DelegateAgent.Status) -> String {
        switch status {
        case .queued: String(localized: "Queued")
        case .running: String(localized: "Running")
        case .completed: String(localized: "Done")
        case .failed: String(localized: "Failed")
        case .interrupted: String(localized: "Stopped")
        }
    }

    static func color(_ status: DelegateAgent.Status) -> Color {
        switch status {
        case .running: Theme.working
        case .failed: Theme.agentFailed
        case .queued: Theme.ink3
        case .completed, .interrupted: Theme.ink2
        }
    }

    // MARK: Live activity

    private var activity: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Live activity")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink2)
                .padding(.top, 18)
                .padding(.bottom, 6)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                if lines.isEmpty {
                    Text(agent.status == .queued ? "Queued" : "Waiting for its first step")
                        .font(.system(size: 14)).foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).padding(.horizontal, 12)
                }
                ForEach(lines) { line in
                    if line.id != lines.first?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                    SubagentLineRow(line: line, running: agent.status == .running && line.id == lines.last?.id && line.kind == .tool)
                }
            }
            .frame(maxWidth: .infinity)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.agentCardLine, lineWidth: 1) }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("agent.activity")
        }
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        switch agent.status {
        case .queued, .running:
            Text(agent.hasGatewayID ? "Steering goes to this agent only, not to Hermes." : "This agent can't be steered from here.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .padding(.top, 10)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("agent.note")
        case .completed:
            result(agent.summary.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Done"), failed: false)
        case .failed:
            result(
                agent.failureReason.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Failed"),
                failed: true
            )
        case .interrupted:
            EmptyView()
        }
    }

    /// "Result", or "Why it failed" with a small red "!": only the label and the mark are red, the body is primary text.
    private func result(_ text: String, failed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if failed {
                    Text("!").font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.agentFailed)
                        .frame(width: 14, height: 14).background(Theme.agentFailedFill, in: Circle())
                }
                Text(failed ? "Why it failed" : "Result")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(failed ? Theme.agentFailed : Theme.ink2)
            }
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.top, 18)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent.result")
    }
}

/// One line of the agent's stream: a done tool (check, mono), the tool running now (blue ring), thinking (italic grey), progress (arrow).
private struct SubagentLineRow: View {
    let line: DelegateAgent.Line
    let running: Bool

    var body: some View {
        HStack(alignment: line.kind == .tool ? .center : .firstTextBaseline, spacing: 10) {
            icon.frame(width: 14, height: 14)
            text
        }
        .padding(.horizontal, 12)
        .padding(.vertical, line.kind == .tool ? 0 : 10)
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        switch line.kind {
        case .tool where running:
            SubagentMark(status: .running, size: 14)
        case .tool:
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink2)
        case .thinking:
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink3)
        case .progress, .summary:
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink2)
        }
    }

    @ViewBuilder
    private var text: some View {
        switch line.kind {
        case .tool:
            let parts = line.text.split(separator: " ", maxSplits: 1).map(String.init)
            HStack(spacing: 5) {
                Text(parts.first ?? "").foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
                if parts.count > 1 { Text(parts[1]).foregroundStyle(Theme.ink3).lineLimit(1).fadeTruncation() }
            }
            .font(.system(size: 13, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
        case .thinking:
            Text(line.text).font(.system(size: 14)).italic().foregroundStyle(Theme.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .progress, .summary:
            Text(line.text).font(.system(size: 14)).foregroundStyle(line.isError ? Theme.agentFailed : Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The glass composer: a field that steers this agent, the Stop pill and Send.
private struct SubagentSteerBar: View {
    let agent: DelegateAgent
    let model: ChatViewModel

    @State private var text = ""
    @State private var busy = false
    @State private var message: Message?
    @FocusState private var focused: Bool

    private struct Message { var text: String; var isError: Bool }

    private var canSend: Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 6) {
            if let message {
                Text(message.text)
                    .font(.system(size: 13))
                    .foregroundStyle(message.isError ? Theme.agentFailed : Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .accessibilityIdentifier("agent.message")
            }
            VStack(alignment: .leading, spacing: 8) {
                TextField("Steer this agent", text: $text, axis: .vertical)
                    .font(.system(size: 16))
                    .lineLimit(1...4)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("agent.steer.field")
                HStack(spacing: 6) {
                    Button(action: stop) {
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 2).fill(Theme.agentStopInk).frame(width: 9, height: 9)
                            Text("Stop agent").font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Theme.agentStopInk)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Theme.agentFailedFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("agent.stop")
                    .padding(.leading, -6)
                    Spacer(minLength: 0)
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Theme.ground)
                            .frame(width: 38, height: 38)
                            .background(Theme.ink, in: Circle())
                            .opacity(canSend ? 1 : 0.35)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send to this agent")
                    .accessibilityIdentifier("agent.steer.send")
                }
            }
            .padding(.leading, 16)
            .padding([.top, .trailing, .bottom], 10)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .onChange(of: text) { if !text.isEmpty, message?.isError == false { message = nil } }
    }

    private func send() {
        let sent = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if try await model.steerAgent(agent, text: sent) {
                    text = ""
                    message = Message(text: String(localized: "Sent. It reads this at its next step."), isError: false)
                } else {
                    message = Message(text: String(localized: "Hermes didn't take that. The agent may have finished."), isError: true)
                }
            } catch {
                message = Message(text: String(localized: "Couldn't send. Try again."), isError: true)
            }
        }
    }

    private func stop() {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if try await !model.interruptAgent(agent) {
                    message = Message(text: String(localized: "Hermes no longer has this agent running."), isError: true)
                }
            } catch {
                message = Message(text: String(localized: "Couldn't stop it. Try again."), isError: true)
            }
        }
    }
}
