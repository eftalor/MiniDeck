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

        // Scoring, per matched letter: 1, plus 8 at a word start, plus 8 right after the previous
        // match, minus the gap since the previous match (at most 3). Plus 6 if the match starts
        // the name; a little less for longer names.
        // The best placement is found exactly with a small table (letters of the query × letters
        // of the name), so a letter is never matched too early or too late: a greedy walk that
        // jumps to the next word start misses "cak" in "Classic Rock Anthems".
        let n = t.count, m = q.count
        let none = Int.min / 4
        let wordStart = (0..<n).map { isWordStart(t, $0) }
        func letter(_ j: Int) -> Int { 1 + (wordStart[j] ? 8 : 0) }
        // score[i][j]: best score for the query's first i+1 letters with letter i at j.
        var score = [[Int]](repeating: [Int](repeating: none, count: n), count: m)
        var from = [[Int]](repeating: [Int](repeating: -1, count: n), count: m)
        for j in 0..<n where t[j] == q[0] { score[0][j] = letter(j) + (j == 0 ? 6 : 0) }
        for i in 1..<m {
            // Best previous match at least 4 letters back (a gap of 3 or more costs a flat 3).
            var far = none, farAt = -1
            for j in 0..<n {
                if j >= 4, score[i - 1][j - 4] > far { far = score[i - 1][j - 4]; farAt = j - 4 }
                guard t[j] == q[i] else { continue }
                var best = none, at = -1
                for (back, bonus) in [(1, 8), (2, -1), (3, -2)] where j - back >= 0 {
                    let s = score[i - 1][j - back]
                    if s > none, s + bonus > best { best = s + bonus; at = j - back }
                }
                if farAt >= 0, far - 3 > best { best = far - 3; at = farAt }
                guard at >= 0 else { continue }
                score[i][j] = best + letter(j)
                from[i][j] = at
            }
        }
        guard let end = (0..<n).filter({ score[m - 1][$0] > none }).max(by: { score[m - 1][$0] < score[m - 1][$1] })
        else { return nil }
        var hits = [end]
        for i in stride(from: m - 1, to: 0, by: -1) { hits.append(from[i][hits.last!]) }
        hits.reverse()
        let total = score[m - 1][end] - n / 10
        // Back to positions in `text`; two folded letters can share one ("ss" from "ß").
        var seen = Set<Int>()
        return (score: total, hits: hits.map { origin[$0] }.filter { seen.insert($0).inserted })
    }

    private static func isWordStart(_ t: [Character], _ i: Int) -> Bool {
        if i == 0 { return true }
        let p = t[i - 1]
        return !(p.isLetter || p.isNumber) || (t[i].isNumber && !p.isNumber)
    }
}
