import Foundation

/// Small fuzzy matcher: the query's letters must appear in order; runs of letters and
/// letters at the start of words score higher. Case and accents are ignored.
/// `hits` are positions in `text` itself (its Characters), ready for highlighting.
public enum Fuzzy {
    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    public static func match(_ query: String, _ text: String) -> (score: Int, hits: [Int])? {
        let q = Array(fold(query)).filter { $0 != " " }
        // Fold one letter at a time: folding can change the length ("ß" becomes "ss",
        // "ﬁ" becomes "fi"), so remember which letter of `text` each folded letter came from.
        var t: [Character] = [], origin: [Int] = []
        for (i, c) in text.enumerated() {
            for f in fold(String(c)) { t.append(f); origin.append(i) }
        }
        guard !q.isEmpty, q.count <= t.count else { return q.isEmpty ? (0, []) : nil }
        // Try every start position for the first letter, keep the best scoring walk.
        var best: (Int, [Int])?
        for start in t.indices where t[start] == q[0] {
            var hits = [start], score = 0, ti = start + 1
            for qc in q.dropFirst() {
                // Prefer the next letter at a word start, else the nearest one.
                var found = -1
                var j = ti
                while j < t.count {
                    if t[j] == qc {
                        if found < 0 { found = j }
                        if j == ti || isWordStart(t, j) { found = j; break }
                    }
                    j += 1
                }
                if found < 0 { hits = []; break }
                hits.append(found); ti = found + 1
            }
            if hits.isEmpty { continue }
            for (k, h) in hits.enumerated() {
                score += 1
                if isWordStart(t, h) { score += 8 }
                if k > 0, hits[k - 1] == h - 1 { score += 8 }
                if k > 0 { score -= min(3, h - hits[k - 1] - 1) }
            }
            if hits[0] == 0 { score += 6 }
            score -= t.count / 10   // a little bonus for shorter names
            if best == nil || score > best!.0 { best = (score, hits) }
        }
        // Back to positions in `text`; two folded letters can share one ("ss" from "ß").
        return best.map { b in
            var seen = Set<Int>()
            return (score: b.0, hits: b.1.map { origin[$0] }.filter { seen.insert($0).inserted })
        }
    }

    private static func isWordStart(_ t: [Character], _ i: Int) -> Bool {
        if i == 0 { return true }
        let p = t[i - 1]
        return !(p.isLetter || p.isNumber) || (t[i].isNumber && !p.isNumber)
    }
}
