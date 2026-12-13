import Foundation

/// TTS self-echo guard: port of Desktop's `voice-tts-echo.ts` (itself a port of `is_tts_echo`). Character-level
/// similarity through a faithful `difflib.SequenceMatcher(None, a, b).ratio()`, with a sliding window over the
/// spoken text for fragments of long replies.
public enum SpeechEcho {
    public static func isEcho(_ transcript: String, spoken: String, tuning: VoiceTuning = .standard) -> Bool {
        let heard = normalizeForCompare(transcript)
        let said = normalizeForCompare(spoken)
        guard !heard.isEmpty, !said.isEmpty else { return false }
        if ratio(heard, said) >= tuning.echoThreshold { return true }
        guard heard.count >= tuning.echoMinFragmentLength, heard.count < said.count else { return false }
        for start in 0...(said.count - heard.count)
        where ratio(heard, Array(said[start..<(start + heard.count)])) >= tuning.echoThreshold {
            return true
        }
        return false
    }

    /// Unicode scalars, like Python `str` indexing (UTF-16 units would split CJK and emoji).
    static func normalizeForCompare(_ text: String) -> [Unicode.Scalar] {
        let collapsed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return Array(collapsed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars)
    }

    /// `difflib.SequenceMatcher(None, a, b).ratio()` — isjunk=None, autojunk=True.
    static func ratio<Element: Hashable>(_ a: [Element], _ b: [Element]) -> Double {
        let total = a.count + b.count
        if total == 0 { return 1 }
        var matcher = Matcher(a: a, b: b)
        return Double(2 * matcher.matchingCharacters()) / Double(total)
    }

    private struct Matcher<Element: Hashable> {
        let a: [Element]
        let b: [Element]
        var b2j: [Element: [Int]] = [:]

        init(a: [Element], b: [Element]) {
            self.a = a
            self.b = b
            for (index, element) in b.enumerated() {
                b2j[element, default: []].append(index)
            }
            // Elements more common than 1% of a 200+-long b are "popular" and never seed a match.
            if b.count >= 200 {
                let limit = b.count / 100 + 1
                b2j = b2j.filter { $0.value.count <= limit }
            }
        }

        mutating func matchingCharacters() -> Int {
            var matches = 0
            var queue: [(Int, Int, Int, Int)] = [(0, a.count, 0, b.count)]
            while let (alo, ahi, blo, bhi) = queue.popLast() {
                let (i, j, k) = longestMatch(alo, ahi, blo, bhi)
                guard k > 0 else { continue }
                matches += k
                if alo < i && blo < j { queue.append((alo, i, blo, j)) }
                if i + k < ahi && j + k < bhi { queue.append((i + k, ahi, j + k, bhi)) }
            }
            return matches
        }

        private func longestMatch(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (Int, Int, Int) {
            var besti = alo
            var bestj = blo
            var bestsize = 0
            var j2len: [Int: Int] = [:]
            for i in alo..<ahi {
                var next: [Int: Int] = [:]
                for j in b2j[a[i]] ?? [] {
                    if j < blo { continue }
                    if j >= bhi { break }
                    let k = (j2len[j - 1] ?? 0) + 1
                    next[j] = k
                    if k > bestsize {
                        besti = i - k + 1
                        bestj = j - k + 1
                        bestsize = k
                    }
                }
                j2len = next
            }
            // bjunk is empty, so CPython's "extend with non-junk" loops always run; this is how popular elements join.
            while besti > alo && bestj > blo && a[besti - 1] == b[bestj - 1] {
                besti -= 1
                bestj -= 1
                bestsize += 1
            }
            while besti + bestsize < ahi && bestj + bestsize < bhi && a[besti + bestsize] == b[bestj + bestsize] {
                bestsize += 1
            }
            return (besti, bestj, bestsize)
        }
    }
}
