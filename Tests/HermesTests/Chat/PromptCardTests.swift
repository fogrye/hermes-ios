import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The connection, input and generic cards: their height is decided by their state alone (a newer frame of the same
/// state, a send in flight or a retried layout does not move what is below), and on a phone on its side each strip
/// fits the ~250 pt above the composer.
@MainActor
struct PromptCardTests {
    private func height<Content: View>(_ content: Content, width: CGFloat) throws -> CGFloat {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
        let controller = UIHostingController(rootView: content)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        let inset = controller.view.safeAreaInsets.top + controller.view.safeAreaInsets.bottom
        return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height - inset
    }

    private static let upright: (CGFloat, UserInterfaceSizeClass) = (390, .regular)
    private static let sideways: (CGFloat, UserInterfaceSizeClass) = (760, .compact)

    private func operation(
        seq: Int = 1, state: ConnectionTargetState = .pending, detail: String? = nil, url: String? = nil
    ) -> ConnectionRequest {
        ConnectionRequest(
            opID: "op-1", sessionID: "rt", seq: seq, toolCallID: "call_9",
            targets: [ConnectionTarget(
                name: "audit-mcp", kind: "mcp", action: "enable", state: state, detail: detail, connectURL: url,
                launch: ConnectionLaunch(isRemote: false, target: "python3 server.py --flag", env: [], cwd: nil)
            )]
        )
    }

    private func connection(_ request: ConnectionRequest, _ shape: (CGFloat, UserInterfaceSizeClass)) -> some View {
        ConnectionCard(request: request, onAnswer: { _ in }).environment(\.verticalSizeClass, shape.1)
    }

    private func input(
        _ kind: InputRequest.Kind = .secret, command: String? = nil, answering: Bool = false, _ shape: (CGFloat, UserInterfaceSizeClass)
    ) -> some View {
        let request = InputRequest(
            id: "srq-s", sessionID: "rt", kind: kind, method: kind == .sudo ? "sudo" : "secret", envVar: "OPENAI_API_KEY",
            prompt: "Paste the key", command: command
        )
        return InputCard(request: request, isAnswering: answering, onAnswer: { _ in }).environment(\.verticalSizeClass, shape.1)
    }

    private func other(
        _ kind: OtherRequest.Kind = .unknown, answering: Bool = false, _ shape: (CGFloat, UserInterfaceSizeClass)
    ) -> some View {
        let request = OtherRequest(id: "srq-o", sessionID: "rt", method: "mcp.future", kind: kind, text: "Allow the future thing?")
        return OtherRequestCard(request: request, isAnswering: answering, onAnswer: { _ in }).environment(\.verticalSizeClass, shape.1)
    }

    // MARK: Connection card

    @Test("a newer frame of the same state moves nothing: the card's height is the state's")
    func connectionHeightIsFixedPerState() throws {
        for shape in [Self.upright, Self.sideways] {
            let first = try height(connection(operation(seq: 1), shape), width: shape.0)
            let again = try height(connection(operation(seq: 1), shape), width: shape.0)
            let newer = try height(connection(operation(seq: 7), shape), width: shape.0)
            #expect(first > 60)
            #expect(abs(first - again) < 0.5 && abs(first - newer) < 0.5, "\(first) / \(again) / \(newer) at \(shape.0)")
        }
    }

    @Test("the card equals itself until a frame changes it, so a repeated frame does not re-render it")
    func connectionEquality() {
        let noop: (ConnectionAnswer) -> Void = { _ in }
        let first = ConnectionCard(request: operation(), onAnswer: noop)
        #expect(first == ConnectionCard(request: operation(), onAnswer: noop))
        #expect(ConnectionCard(request: operation(), onAnswer: noop) != ConnectionCard(request: operation(seq: 2), onAnswer: noop))
    }

    @Test("on its side the connection card with its launch line fits above the composer, and is shorter than upright")
    func connectionFitsOnItsSide() throws {
        let sideways = try height(connection(operation(), Self.sideways), width: Self.sideways.0)
        let upright = try height(connection(operation(), Self.upright), width: Self.upright.0)
        #expect(sideways < 250, "on its side: \(sideways)")
        #expect(sideways < upright, "upright \(upright), on its side \(sideways)")
    }

    @Test("a row that is working (no link yet) and one that is done show no button: both are shorter than the pending row")
    func connectionRowsWithoutVerbsAreShorter() throws {
        let width = Self.upright.0
        let pending = try height(connection(operation(), Self.upright), width: width)
        let working = try height(connection(operation(state: .initiated, detail: "Starting…"), Self.upright), width: width)
        let done = try height(connection(operation(state: .connected), Self.upright), width: width)
        #expect(working < pending && done < pending, "pending \(pending), working \(working), done \(done)")
    }

    // MARK: Input card

    @Test("a send in flight dims the buttons but never changes the card's height")
    func inputHeightIgnoresTheSend() throws {
        for shape in [Self.upright, Self.sideways] {
            for kind in [InputRequest.Kind.secret, .sudo, .vaultCode, .vaultUnlock, .vaultSaveLogin] {
                let idle = try height(input(kind, command: kind == .sudo ? "sudo apt-get install jq" : nil, shape), width: shape.0)
                let sending = try height(
                    input(kind, command: kind == .sudo ? "sudo apt-get install jq" : nil, answering: true, shape), width: shape.0
                )
                #expect(abs(idle - sending) < 0.5, "\(kind) at \(shape.0): \(idle) / \(sending)")
            }
        }
    }

    @Test("the sudo card names the command it is for and is taller than the secret card; saving a login asks for two fields")
    func inputKindsDiffer() throws {
        let width = Self.upright.0
        let secret = try height(input(.secret, Self.upright), width: width)
        let sudo = try height(input(.sudo, command: "sudo apt-get install jq", Self.upright), width: width)
        let login = try height(input(.vaultSaveLogin, Self.upright), width: width)
        #expect(sudo > secret, "secret \(secret), sudo \(sudo)")
        #expect(login > secret, "secret \(secret), login \(login)")
    }

    @Test("on its side every input card fits above the composer")
    func inputFitsOnItsSide() throws {
        for kind in [InputRequest.Kind.secret, .sudo, .vaultCode, .vaultUnlock] {
            let value = try height(
                input(kind, command: kind == .sudo ? "sudo apt-get install jq" : nil, Self.sideways), width: Self.sideways.0
            )
            #expect(value < 250, "\(kind) on its side: \(value)")
        }
    }

    // MARK: Generic card

    @Test("the generic card: a send in flight changes nothing; only a kind that takes words has a field")
    func otherHeights() throws {
        for shape in [Self.upright, Self.sideways] {
            let idle = try height(other(.unknown, shape), width: shape.0)
            let sending = try height(other(.unknown, answering: true, shape), width: shape.0)
            #expect(abs(idle - sending) < 0.5, "at \(shape.0): \(idle) / \(sending)")
        }
        let words = try height(other(.unknown, Self.upright), width: Self.upright.0)
        let pick = try height(other(.themePick, Self.upright), width: Self.upright.0)
        #expect(words > pick, "with a field \(words), without \(pick)")
        #expect(try height(other(.unknown, Self.sideways), width: Self.sideways.0) < 250)
    }

    // MARK: Words outside the chat

    @Test("what the Lock Screen says about a credential or unknown prompt names no variable, site, command or prompt text")
    func summariesAreNeverSensitive() {
        let secret = InputRequest(
            id: "a", sessionID: "rt", kind: .secret, method: "secret", envVar: "OPENAI_API_KEY", prompt: "Paste sk-live-123"
        )
        let sudo = InputRequest(id: "b", sessionID: "rt", kind: .sudo, method: "sudo", command: "sudo rm -rf /secret-dir")
        let vault = InputRequest(id: "c", sessionID: "rt", kind: .vaultCode, method: "vault.code", subject: "bank.example")
        let unknown = OtherRequest(id: "d", sessionID: "rt", method: "x", kind: .unknown, text: "Your code is 424242")
        let all = [ServerRequest.input(secret), .input(sudo), .input(vault), .other(unknown)].map(PromptCopy.summary(of:))
        for text in all {
            for leak in ["OPENAI", "sk-live", "rm -rf", "secret-dir", "bank.example", "424242"] {
                #expect(!text.contains(leak), "\(text) leaks \(leak)")
            }
        }
        #expect(all[0] == "Hermes needs a value to continue." && all[3] == "Hermes has a request for you.")
    }
}
