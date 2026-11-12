import HermesChat

/// The words of the status line under a running turn. The server's own line is kept where it says something (a named
/// provider wait, a status it wrote), its spinner frames are dropped (the working indicator is the app's own, see
/// `WorkingIndicatorStyle`), and while tool activity is hidden no tool is named: not the one being prepared ("Running
/// terminal…"), not its progress, not the one that runs.
nonisolated enum StatusLabel {
    static let thinking = "Thinking"
    static let working = "Working"

    static func text(_ raw: String?, kind: StatusKind, showsToolActivity: Bool, toolRunning: Bool = false) -> String {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch kind {
        case .tool where !showsToolActivity:
            return working
        case .tool, .wait, .server:
            if !text.isEmpty { return text }
        case .spinner:
            break
        }
        return toolRunning && !showsToolActivity ? working : thinking
    }
}
