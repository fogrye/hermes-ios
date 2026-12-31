import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

private func commandEntry(_ command: String) -> CommandCatalog.Entry {
    CommandCatalog.Entry(
        command: command, description: "desc of \(command)", category: "Session", kind: .command,
        argumentMode: .text, desktopDisposition: nil
    )
}

/// What the hosted field reports back to its owner.
@MainActor
@Observable
private final class FieldProbe {
    var focused = false
    var keys: [ComposerKey] = []
}

private struct FieldHost: View {
    let model: ComposerViewModel
    let probe: FieldProbe

    var body: some View {
        DraftField(
            model: model,
            isFocused: Binding(get: { probe.focused }, set: { probe.focused = $0 }),
            onKey: { key, _ in
                probe.keys.append(key)
                return key == .return
            }
        )
        .padding(.horizontal, 16)
    }
}

@MainActor
private final class Mounted {
    var window: UIWindow?
    weak var field: ComposerTextView?
    init<Content: View>(_ content: Content) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Taller than wide: a window wider than tall has a compact height (a phone on its side), where the field grows less.
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 700)
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        field = Self.find(in: window)
    }

    func unmount() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private static func find(in view: UIView) -> ComposerTextView? {
        if let field = view as? ComposerTextView { return field }
        for child in view.subviews {
            if let found = find(in: child) { return found }
        }
        return nil
    }
}

@MainActor
@Suite("Composer text view")
struct ComposerTextViewTests {
    private func model(draft: String = "", catalog: Bool = false) async -> ComposerViewModel {
        let recorder = FakeVoiceRecorder()
        let model = ComposerViewModel(makeRecorder: { recorder }, makeTranscriber: { FakeTranscriber(result: .success("")) })
        if catalog {
            let gateway = FakeGateway()
            gateway.chat.update { $0.catalog = CommandCatalog(entries: [commandEntry("/new"), commandEntry("/retry")]) }
            let suggestions = ComposerSuggestionsModel(
                service: gateway, scope: { .init(runtimeID: "rt1", profile: nil) }, sleep: { _ in }, debounce: .zero
            )
            model.suggestions = suggestions
            model.draft = "/"
            _ = await eventually { suggestions.catalogRevision > 0 }
            model.draft = ""
        }
        model.draft = draft
        return model
    }

    private func highlighted(_ view: ComposerTextView) -> [String] {
        var found: [String] = []
        let storage = view.textStorage
        storage.enumerateAttribute(.composerHighlight, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { found.append((storage.string as NSString).substring(with: range)) }
        }
        return found
    }

    private func settle() async {
        for _ in 0..<5 { await drainMainActor() }
    }

    // MARK: Text

    @Test("the first frame has the restored draft, no placeholder and its height")
    func firstFrame() async throws {
        let model = await model(draft: "restored")
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        #expect(field.text == "restored")
        #expect(!field.showsPlaceholder)
        #expect(field.frame.height > 0)
    }

    @Test("typing writes the draft, and the model's echo moves neither the text nor the caret")
    func typingKeepsTheCaret() async throws {
        let model = await model(draft: "hello")
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        field.selectedRange = NSRange(location: 2, length: 0)
        field.insertText("X")
        field.delegate?.textViewDidChange?(field)
        #expect(model.draft == "heXllo")
        await settle()
        #expect(field.text == "heXllo")
        #expect(field.selectedRange == NSRange(location: 3, length: 0), "the caret stayed after the typed character")
    }

    @Test("an outside change (accepted suggestion, cleared after send) replaces the text and puts the caret at the end")
    func outsideChange() async throws {
        let model = await model()
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        #expect(field.showsPlaceholder)
        model.draft = "abc def"
        #expect(await eventually { field.text == "abc def" })
        #expect(field.selectedRange == NSRange(location: 7, length: 0))
        #expect(!field.showsPlaceholder)
        model.draft = ""
        #expect(await eventually { field.text.isEmpty })
        #expect(field.showsPlaceholder)
    }

    @Test("a word being composed is never restyled or replaced by the model's echo")
    func markedText() async throws {
        let model = await model(catalog: true)
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        field.setMarkedText("/new", selectedRange: NSRange(location: 4, length: 0))
        field.delegate?.textViewDidChange?(field)
        await settle()
        #expect(field.markedTextRange != nil, "the composition survived the model echo")
        #expect(highlighted(field).isEmpty, "no attributes while a word is being composed")
        field.unmarkText()
        field.delegate?.textViewDidChange?(field)
        #expect(highlighted(field) == ["/new"], "restyled once the word is confirmed")
    }

    // MARK: Highlights

    @Test("a command and an @file reference are marked; a token that stops being one loses it")
    func highlights() async throws {
        let model = await model(draft: "/new look at @file:README.md, ok", catalog: true)
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        #expect(highlighted(field) == ["/new", "@file:README.md"])

        field.selectedRange = NSRange(location: 4, length: 0)
        field.insertText("x")
        field.delegate?.textViewDidChange?(field)
        #expect(highlighted(field) == ["@file:README.md"], "/newx is no command")
        #expect(model.draft.hasPrefix("/newx look"))
    }

    @Test("a keystroke restyles only the tokens it changed: other attributes elsewhere stay")
    func restyleIsLocal() async throws {
        let model = await model(draft: "/new and @file:a.txt", catalog: true)
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        // A sentinel on the first token and on the plain text between: anything that rewrote the whole text would lose them.
        field.textStorage.addAttribute(.kern, value: 0.5, range: NSRange(location: 0, length: 4))
        field.textStorage.addAttribute(.kern, value: 0.5, range: NSRange(location: 5, length: 4))
        field.selectedRange = NSRange(location: field.text.count, length: 0)
        field.insertText("b")
        field.delegate?.textViewDidChange?(field)
        #expect(highlighted(field) == ["/new", "@file:a.txtb"])
        #expect(field.textStorage.attribute(.kern, at: 1, effectiveRange: nil) != nil, "the unchanged token was not touched")
        #expect(field.textStorage.attribute(.kern, at: 6, effectiveRange: nil) != nil, "plain text was not touched")
    }

    @Test("the catalog arriving after the draft marks the command in place")
    func catalogArrives() async throws {
        let model = await model()
        let gateway = FakeGateway()
        gateway.chat.update { $0.catalog = CommandCatalog(entries: [commandEntry("/new")]) }
        let suggestions = ComposerSuggestionsModel(
            service: gateway, scope: { .init(runtimeID: "rt1", profile: nil) }, sleep: { _ in }, debounce: .zero
        )
        model.suggestions = suggestions
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        // The catalog is fetched asynchronously once the draft opens with a slash: it lands after the text did.
        model.draft = "/new"
        #expect(await eventually { field.text == "/new" })
        #expect(await eventually { suggestions.catalogRevision > 0 })
        #expect(await eventually { self.highlighted(field) == ["/new"] })
    }

    // MARK: Height

    @Test("the field grows from one line to six and then scrolls")
    func growth() async throws {
        let model = await model()
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        func height(of lines: Int) async throws -> CGFloat {
            let draft = (1...lines).map(String.init).joined(separator: "\n")
            model.draft = draft
            #expect(await eventually { field.text == draft })
            mounted.window?.layoutIfNeeded()
            return field.height(fitting: 300)
        }
        let one = try await height(of: 1)
        let two = try await height(of: 2)
        let five = try await height(of: 5)
        let six = try await height(of: 6)
        let seven = try await height(of: 7)
        let twenty = try await height(of: 20)
        #expect(two > one && five > two && six > five, "a line adds its own height")
        #expect(abs((two - one) * 4 - (five - one)) < 1, "every line adds the same")
        #expect(seven == six && twenty == six, "capped at six lines")
        #expect(await eventually { mounted.window?.layoutIfNeeded(); return abs(field.bounds.height - six) < 0.5 && field.isScrollEnabled },
                "past six lines the field is six lines tall and scrolls")
        _ = try await height(of: 6)
        #expect(
            await eventually { mounted.window?.layoutIfNeeded(); return abs(field.bounds.height - six) < 0.5 && !field.isScrollEnabled },
            "six lines fit and do not scroll"
        )
        model.draft = ""
        #expect(await eventually { field.text.isEmpty })
        mounted.window?.layoutIfNeeded()
        #expect(field.height(fitting: 300) == one, "an empty field is one line tall")
    }

    @Test("a window of compact height (a phone on its side) caps the field at two lines")
    func compactCap() async throws {
        let model = await model()
        let mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
        let field = try #require(mounted.field)
        let draft = (1...20).map(String.init).joined(separator: "\n")
        model.draft = draft
        #expect(await eventually { field.text == draft })
        mounted.window?.layoutIfNeeded()
        let tall = field.height(fitting: 300)
        field.visibleLines = ComposerTextView.compactMaxLines
        let short = field.height(fitting: 300)
        #expect(short < tall, "two lines are shorter than six")
        model.draft = "1\n2"
        #expect(await eventually { field.text == "1\n2" })
        mounted.window?.layoutIfNeeded()
        #expect(field.height(fitting: 300) == short, "two lines fit exactly")
        field.visibleLines = ComposerTextView.maxLines
        #expect(field.height(fitting: 300) == short, "the height of two lines of text is the same under either cap")
    }

    @Test("seven lines in the two-line field of a phone on its side: the window holds two whole lines and rests on a line")
    func compactWindowHoldsWholeLines() async throws {
        let model = await model()
        let host = FieldHost(model: model, probe: FieldProbe()).environment(\.verticalSizeClass, .compact)
        let mounted = try Mounted(host)
        let field = try #require(mounted.field)
        #expect(await eventually { mounted.window?.layoutIfNeeded(); return field.visibleLines == ComposerTextView.compactMaxLines })
        let draft = (1...7).map(String.init).joined(separator: "\n")
        model.draft = draft
        #expect(await eventually { field.text == draft })
        field.selectedRange = NSRange(location: (draft as NSString).length, length: 0)
        #expect(await eventually { mounted.window?.layoutIfNeeded(); return field.isScrollEnabled })
        field.scrollRangeToVisible(field.selectedRange)
        mounted.window?.layoutIfNeeded()
        let pitch = field.contentSize.height / 7
        #expect(abs(field.bounds.height - 2 * pitch) < 1, "two lines of \(pitch) pt in a window of \(field.bounds.height) pt")
        // UIKit animates the scroll to the caret (about 80 ms); it ends with five of the seven lines above the window.
        #expect(
            await eventually { abs(field.contentOffset.y / pitch - 5) < 0.05 },
            "the window starts \(field.contentOffset.y / pitch) lines down, not 5: the line above would show in part"
        )
    }

    // MARK: Focus

    @Test("the binding focuses the field, and ending the edit clears the binding")
    func focus() async throws {
        let probe = FieldProbe()
        let mounted = try Mounted(FieldHost(model: await model(), probe: probe))
        let field = try #require(mounted.field)
        probe.focused = true
        #expect(await eventually { field.isFirstResponder })
        _ = field.resignFirstResponder()
        #expect(await eventually { !probe.focused })
        field.becomeFirstResponder()
        #expect(await eventually { probe.focused }, "the user's own tap reports back")
        probe.focused = false
        #expect(await eventually { !field.isFirstResponder })
    }

    // MARK: Keys

    @Test("hardware key codes and modifiers map onto the composer's")
    func keyMapping() {
        #expect(ComposerKey(keyCode: .keyboardReturnOrEnter) == .return)
        #expect(ComposerKey(keyCode: .keypadEnter) == .return)
        #expect(ComposerKey(keyCode: .keyboardTab) == .tab)
        #expect(ComposerKey(keyCode: .keyboardUpArrow) == .up)
        #expect(ComposerKey(keyCode: .keyboardDownArrow) == .down)
        #expect(ComposerKey(keyCode: .keyboardEscape) == .escape)
        #expect(ComposerKey(keyCode: .keyboardA) == nil)
        #expect(EventModifiers([.shift, .command]) == [.shift, .command])
        #expect(EventModifiers(UIKeyModifierFlags([.shift, .alternate])) == [.shift, .option])
        #expect(EventModifiers(UIKeyModifierFlags([.command, .control])) == [.command, .control])
        #expect(EventModifiers(UIKeyModifierFlags()).isEmpty)
    }

    // MARK: Memory

    @Test("a field that goes away frees its view, its coordinator and the model")
    func freed() async throws {
        weak var weakModel: ComposerViewModel?
        weak var weakField: ComposerTextView?
        var mounted: Mounted?
        do {
            let model = await model(draft: "/new text", catalog: true)
            weakModel = model
            mounted = try Mounted(FieldHost(model: model, probe: FieldProbe()))
            weakField = mounted?.field
            #expect(weakField != nil)
            await settle()
        }
        mounted?.unmount()
        mounted = nil
        let freed = await eventually { weakModel == nil && weakField == nil }
        #expect(freed, "the composer's text view (\(weakField == nil ? "freed" : "alive")) or model (\(weakModel == nil ? "freed" : "alive")) outlived its screen")
    }

    // MARK: Menu

    @Test("the edit menu has no Format submenu")
    func noFormatMenu() async throws {
        let mounted = try Mounted(FieldHost(model: await model(), probe: FieldProbe()))
        let field = try #require(mounted.field)
        #expect(!field.allowsEditingTextAttributes)
    }
}
