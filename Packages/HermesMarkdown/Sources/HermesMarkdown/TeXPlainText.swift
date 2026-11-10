import Foundation

/// A plain-text rendering of a TeX formula: what is shown while the real typesetting is not ready (or cannot be made)
/// and what VoiceOver and the pasteboard get next to the source. Not a typesetter: Greek letters, operators and
/// relations become their Unicode characters, `x^2` and `a_i` use superscript and subscript characters where Unicode has
/// them, `\frac{a}{b}` becomes `a/b`, `\sqrt{x}` becomes `√x`, everything else loses its backslash and braces.
public enum TeXPlainText {
    public static func convert(_ source: String) -> String {
        var parser = Parser(Array(source.unicodeScalars))
        return parser.parseSequence(until: nil).replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tables

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
        "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗", "star": "⋆", "circ": "∘", "bullet": "•",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼",
        "simeq": "≃", "cong": "≅", "propto": "∝", "ll": "≪", "gg": "≫", "prec": "≺", "succ": "≻",
        "infty": "∞", "partial": "∂", "nabla": "∇", "forall": "∀", "exists": "∃", "nexists": "∄", "emptyset": "∅",
        "varnothing": "∅", "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "supset": "⊃", "subseteq": "⊆",
        "supseteq": "⊇", "cup": "∪", "cap": "∩", "setminus": "∖", "wedge": "∧", "land": "∧", "vee": "∨", "lor": "∨",
        "neg": "¬", "lnot": "¬", "oplus": "⊕", "otimes": "⊗", "angle": "∠", "perp": "⊥", "parallel": "∥", "mid": "∣",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
        "Leftrightarrow": "⇔", "implies": "⟹", "iff": "⟺", "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
        "sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "oint": "∮", "coprod": "∐",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "degree": "°", "prime": "′",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "|": "‖",
        "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "wp": "℘", "dagger": "†",
        "quad": " ", "qquad": "  ", ",": " ", ";": " ", ":": " ", " ": " ", "!": "", "{": "{", "}": "}", "%": "%",
        "$": "$", "&": "&", "#": "#", "_": "_", "\\": " ", "left": "", "right": "", "big": "", "Big": "", "bigg": "",
        "Bigg": "", "displaystyle": "", "textstyle": "", "limits": "", "nolimits": "",
    ]

    private static let blackboard: [Character: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "H": "ℍ", "E": "𝔼",
    ]

    /// Commands whose argument is shown as it is.
    private static let transparent: Set<String> = [
        "text", "textbf", "textit", "textrm", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "mathscr",
        "mathfrak", "operatorname", "boldsymbol", "bm", "vec", "hat", "bar", "tilde", "dot", "ddot", "overline",
        "underline", "widehat", "widetilde", "overrightarrow", "boxed", "mbox", "hbox", "phantom", "cancel",
    ]

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "T": "ᵀ", "x": "ˣ", "k": "ᵏ", "m": "ᵐ",
        "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "j": "ʲ", "l": "ˡ", "o": "ᵒ",
        "p": "ᵖ", "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "y": "ʸ", "z": "ᶻ",
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ",
        "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ",
    ]

    // MARK: Parser

    private struct Parser {
        let s: [Unicode.Scalar]
        var i = 0
        var depth = 0
        static let maxDepth = 32

        init(_ scalars: [Unicode.Scalar]) { s = scalars }

        mutating func parseSequence(until close: Unicode.Scalar?) -> String {
            var out = ""
            while i < s.count {
                let c = s[i]
                if let close, c == close { return out }
                switch c {
                case "{":
                    i += 1
                    depth += 1
                    out += depth < Self.maxDepth ? parseSequence(until: "}") : ""
                    depth -= 1
                    if i < s.count, s[i] == "}" { i += 1 }
                case "}":
                    i += 1
                case "\\":
                    out += command()
                case "^":
                    i += 1
                    out += script(superscripts, marker: "^")
                case "_":
                    i += 1
                    out += script(subscripts, marker: "_")
                case "~":
                    i += 1
                    out += " "
                default:
                    out.unicodeScalars.append(c)
                    i += 1
                }
            }
            return out
        }

        /// The braced group or single token after `^` / `_`, as script characters when Unicode has them all.
        private mutating func script(_ table: [Character: Character], marker: Character) -> String {
            let argument = takeArgument()
            let mapped = argument.map { table[$0] }
            if !argument.isEmpty, !mapped.contains(where: { $0 == nil }) { return String(mapped.compactMap { $0 }) }
            return argument.count == 1 ? "\(marker)\(argument)" : "\(marker)(\(argument))"
        }

        private mutating func takeArgument() -> String {
            while i < s.count, s[i] == " " { i += 1 }
            guard i < s.count else { return "" }
            if s[i] == "{" {
                i += 1
                depth += 1
                let inner = depth < Self.maxDepth ? parseSequence(until: "}") : ""
                depth -= 1
                if i < s.count, s[i] == "}" { i += 1 }
                return inner
            }
            if s[i] == "\\" { return command() }
            let c = s[i]
            i += 1
            return String(Character(c))
        }

        private mutating func command() -> String {
            i += 1
            // `\frac\frac\frac…` and `^\sqrt\sqrt…` nest through the arguments without a brace: depth counts them too.
            depth += 1
            defer { depth -= 1 }
            guard i < s.count, depth < Self.maxDepth else { return "" }
            var name = ""
            if s[i].properties.isAlphabetic {
                while i < s.count, s[i].properties.isAlphabetic, s[i].isASCII {
                    name.unicodeScalars.append(s[i])
                    i += 1
                }
            } else {
                name = String(Character(s[i]))
                i += 1
            }
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let numerator = takeArgument()
                let denominator = takeArgument()
                return "\(group(numerator))/\(group(denominator))"
            case "sqrt":
                if i < s.count, s[i] == "[" {
                    i += 1
                    var index = ""
                    while i < s.count, s[i] != "]" { index.unicodeScalars.append(s[i]); i += 1 }
                    if i < s.count { i += 1 }
                    let radicand = takeArgument()
                    return "\(index)√\(group(radicand))"
                }
                return "√\(group(takeArgument()))"
            case "binom", "dbinom", "tbinom":
                return "C(\(takeArgument()), \(takeArgument()))"
            case "mathbb":
                let argument = takeArgument()
                return argument.count == 1 ? Self.blackboardLetter(argument) : argument
            case "begin", "end":
                _ = takeArgument()
                return name == "end" ? "" : " "
            default:
                break
            }
            if TeXPlainText.transparent.contains(name) { return takeArgument() }
            if let symbol = TeXPlainText.symbols[name] { return symbol }
            return name
        }

        private func group(_ text: String) -> String {
            let simple = !text.contains(where: { " +-*/=<>".contains($0) })
            return simple ? text : "(\(text))"
        }

        private static func blackboardLetter(_ text: String) -> String {
            guard let first = text.first else { return text }
            return TeXPlainText.blackboard[first] ?? text
        }
    }
}
