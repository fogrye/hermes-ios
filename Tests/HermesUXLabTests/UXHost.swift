import Foundation

/// The file bridge to the Mac (`scripts/ux/ux_host.py`): the test runner lives in the simulator and cannot start processes, so
/// server faults, the second client, simctl, video and log slices are requests the host daemon runs. Blocking by design: a
/// scenario asks, waits for the answer and goes on.
enum UXHost {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let ctl = environment["UX_CTL"] ?? ""
    nonisolated static let out = environment["UX_OUT"] ?? ""
    nonisolated static let tag = environment["UX_TAG"] ?? "dev"
    nonisolated static let udid = environment["UX_UDID"] ?? ""
    nonisolated static var isAvailable: Bool { !ctl.isEmpty }

    struct Reply {
        var ok: Bool
        var out: String
    }

    /// Sends one request and waits for its reply (the run loop keeps turning, so XCTest's own machinery is not starved).
    @discardableResult
    static func call(_ op: String, args: [String] = [], extra: [String: Any] = [:], timeout: TimeInterval = 150) -> Reply {
        guard isAvailable else { return Reply(ok: false, out: "no host bridge (UX_CTL is not set)") }
        var body: [String: Any] = ["op": op, "args": args]
        for (key, value) in extra { body[key] = value }
        body["timeout"] = Int(timeout) - 5
        let id = UUID().uuidString.prefix(8).lowercased()
        let request = "\(ctl)/req-\(id).json"
        let reply = "\(ctl)/resp-\(id).json"
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return Reply(ok: false, out: "bad request") }
        // Written under another name and renamed, so the host never reads half a file.
        let temporary = "\(ctl)/tmp-\(id).json"
        FileManager.default.createFile(atPath: temporary, contents: data)
        try? FileManager.default.moveItem(atPath: temporary, toPath: request)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let raw = FileManager.default.contents(atPath: reply),
               let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                try? FileManager.default.removeItem(atPath: reply)
                return Reply(ok: object["ok"] as? Bool ?? false, out: object["out"] as? String ?? "")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        return Reply(ok: false, out: "the host did not answer \(op) within \(Int(timeout)) s")
    }

    // MARK: Server faults

    @discardableResult
    static func stack(_ args: String..., timeout: TimeInterval = 190) -> Reply { call("stack", args: args, timeout: timeout) }

    /// The second device: `ux_client.py` arguments (`send ID TEXT`, `stop ID`, `history ID`, …); the JSON it printed.
    @discardableResult
    static func client(_ args: String..., async: Bool = false, timeout: TimeInterval = 150) -> Reply {
        call("client", args: args, extra: async ? ["async": true] : [:], timeout: timeout)
    }

    @discardableResult
    static func sim(_ args: String...) -> Reply { call("sim", args: args, timeout: 60) }
}
