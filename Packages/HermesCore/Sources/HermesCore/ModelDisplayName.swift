import Foundation

/// Friendly model names, a port of Hermes Desktop's `lib/model-status-label.ts` (`modelDisplayParts`, `displayModelName`,
/// `modelVariantTag`, `formatModelPillLabel`, `providerDisplayName`) so a model reads the same on every surface:
/// `claude-opus-4-5-20251101` is "Opus 4.5", `claude-sonnet-5[1m]` is "Sonnet 5 1M".
public enum ModelDisplayName {
    /// A clean name plus an optional variant tag (Fast, Flash, a quant such as Q4, a context window such as 1M).
    public struct Parts: Hashable, Sendable {
        public var name: String
        public var tag: String

        public init(name: String, tag: String) {
            self.name = name
            self.tag = tag
        }
    }

    /// "Opus 4.8 Fast": the variant tag is part of the name so `…-4.8` and `…-4.8-fast` never read the same.
    public static func displayName(_ model: String) -> String {
        let parts = parts(model)
        return parts.tag.isEmpty ? parts.name : "\(parts.name) \(parts.tag)"
    }

    /// Name and tag split on the trailing variant, quant and context-window suffixes.
    public static func parts(_ model: String) -> Parts {
        let split = splitTrailingTags(baseID(model))
        var base = split.base
        var tags = [split.variant, split.quant].filter { !$0.isEmpty }

        // Anthropic's `[1m]` route suffix selects the 1M-context window: a tag, not raw brackets.
        if let range = base.range(of: #"\[(\d+[mk])\]$"#, options: [.regularExpression, .caseInsensitive]) {
            let window = base[range].dropFirst().dropLast()
            tags.append(window.uppercased())
            base.removeSubrange(range)
        }
        // A trailing date pin (`…-20251101`) is snapshot noise.
        base = base.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)

        let name = prettify(base)
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return Parts(name: name.isEmpty ? (trimmed.isEmpty ? "No model" : trimmed) : name, tag: tags.joined(separator: " "))
    }

    /// The variant tag a model id carries (Fast, Flash, Thinking, Preview, Latest); quant and window tags are not variants.
    public static func variantTag(_ model: String) -> String {
        splitTrailingTags(baseID(model)).variant
    }

    /// Composer model-pill label: the name plus a speed or variant tag when one applies ("GPT-5.5 · Fast"). The reasoning
    /// level has its own pill.
    public static func pillLabel(_ model: String, fastMode: Bool = false, serviceTier: String? = nil) -> String {
        let name = parts(model).name
        let tag: String
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tag = ""
        } else if serviceTier == "ultrafast" {
            tag = "Ultrafast"
        } else if fastMode {
            tag = "Fast"
        } else {
            tag = variantTag(model)
        }
        return tag.isEmpty ? name : "\(name) · \(tag)"
    }

    /// The id without its provider prefix ("anthropic/claude-opus-4.6" → "claude-opus-4.6").
    public static func baseID(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    /// Provider labels where the slug alone would mislead (`xai-oauth` is not plain `xai`); other slugs pass through.
    public static func providerName(_ provider: String) -> String {
        let trimmed = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        return providerNames[trimmed.lowercased()] ?? trimmed
    }

    // MARK: - Implementation

    private static let providerNames: [String: String] = [
        "anthropic": "Anthropic Account",
        "claude-code": "Anthropic OAuth: Required Extra Usage Credits to Use Subscription",
        "minimax-oauth": "MiniMax",
        "nous": "Nous Portal",
        "openai-codex": "ChatGPT or Codex Subscription",
        "qwen-oauth": "Qwen Code",
        "xai": "xAI",
        "xai-oauth": "xAI Grok",
    ]

    /// Trailing id variants that render as a tag rather than collapsing two distinct ids to one name.
    private static let variantTags: [(suffix: String, label: String)] = [
        ("-fast", "Fast"), ("-flash", "Flash"), ("-thinking", "Thinking"), ("-preview", "Preview"), ("-latest", "Latest"),
    ]

    private static let vendorCasing: [(word: String, replacement: String)] = [
        ("Deepseek", "DeepSeek"), ("Glm", "GLM"), ("Minimax", "MiniMax"), ("Openai", "OpenAI"), ("Ernie", "ERNIE"),
        ("Mimo", "MiMo"), ("Bge", "BGE"), ("Vl", "VL"), ("It", "IT"), ("Fp8", "FP8"), ("Ai", "AI"),
    ]

    /// Parameter counts and active-parameter counts are written 8B, 235B, A22B, never 8b.
    private static let parameterCount = regex(#"\b(a?)(\d+(?:\.\d+)?)b\b"#, options: .caseInsensitive)

    private static let vendorPatterns: [(NSRegularExpression, String)] = vendorCasing.map {
        (regex("\\b\($0.word)\\b"), $0.replacement)
    }

    private static let quantSuffix = regex(
        #"-(?:UD-)?(Q\d(?:_[A-Z0-9]+)*|IQ\d(?:_[A-Z0-9]+)*|F16|BF16)$"#, options: .caseInsensitive
    )

    private static let instructSuffix = regex(#"-(?:Instruct|Chat)(?:-\d{4})?$"#, options: .caseInsensitive)

    /// The patterns are literals of this file: one that fails to compile is a programming error.
    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("invalid pattern \(pattern): \(error)")
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }

    /// JavaScript's `text.replace(/\b\w/g, upper)`: the first word character after every non-word character.
    private static func titleCase(_ text: String) -> String {
        var result = ""
        var previousIsWord = false
        for character in text {
            let isWord = isWordCharacter(character)
            result += isWord && !previousIsWord ? character.uppercased() : String(character)
            previousIsWord = isWord
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func applyVendorCasing(_ text: String) -> String {
        var cased = text
        let whole = { NSRange(cased.startIndex..., in: cased) }
        let counts = parameterCount.matches(in: cased, range: whole()).reversed()
        for match in counts {
            guard let prefix = Range(match.range(at: 1), in: cased), let size = Range(match.range(at: 2), in: cased),
                  let full = Range(match.range, in: cased) else { continue }
            cased.replaceSubrange(full, with: cased[prefix].uppercased() + cased[size] + "B")
        }
        for (pattern, replacement) in vendorPatterns {
            cased = pattern.stringByReplacingMatches(in: cased, range: whole(), withTemplate: replacement)
        }
        return cased
    }

    private static func hasPrefix(_ prefix: String, _ text: String) -> Bool {
        text.lowercased().hasPrefix(prefix)
    }

    private static func prettify(_ base: String) -> String {
        if hasPrefix("claude-", base) {
            // Anthropic spells versions with hyphens (`haiku-4-5`); the human name is dotted ("Haiku 4.5").
            var rest = String(base.dropFirst("claude-".count))
            rest = rest.replacingOccurrences(of: #"(\d)-(?=\d)"#, with: "$1.", options: .regularExpression)
            rest = rest.replacingOccurrences(of: "-", with: " ")
            return applyVendorCasing(titleCase(rest))
        }
        if hasPrefix("gpt-", base) {
            return "GPT-" + base.dropFirst("gpt-".count)
        }
        if hasPrefix("gemini-", base) {
            let rest = "Gemini " + base.dropFirst("gemini-".count)
            return applyVendorCasing(titleCase(rest.replacingOccurrences(of: "-", with: " ")))
        }
        return applyVendorCasing(titleCase(base.replacingOccurrences(of: "-", with: " ")))
    }

    /// Splits the trailing variant tag and GGUF quant, in either order: `…-flash-Q4_K_XL` and `…-Q4_K_XL-flash` are one model.
    private static func splitTrailingTags(_ id: String) -> (base: String, variant: String, quant: String) {
        var base = id
        var variant = ""
        var quant = ""
        var progress = true
        while progress {
            progress = false
            if variant.isEmpty {
                for (suffix, label) in variantTags where base.lowercased().hasSuffix(suffix) {
                    variant = label
                    base.removeLast(suffix.count)
                    progress = true
                    break
                }
            }
            if quant.isEmpty, let match = quantSuffix.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
               let whole = Range(match.range, in: base), let token = Range(match.range(at: 1), in: base) {
                quant = String(base[token].split(separator: "_")[0]).uppercased()
                base.removeSubrange(whole)
                // Instruct/chat markers are noise once the quant confirmed a local build.
                if let marker = instructSuffix.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
                   let markerRange = Range(marker.range, in: base) {
                    base.removeSubrange(markerRange)
                }
                progress = true
            }
        }
        return (base, variant, quant)
    }
}
