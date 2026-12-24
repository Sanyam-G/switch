import Foundation

/// Picker visibility and type-to-filter ranking.
enum WindowFilter {
    static func applyVisibility(active: inout [WindowInfo], cross: inout [WindowInfo],
                                hideMinimized: Bool, hiddenApps: [WindowInfo]) {
        if hideMinimized {
            active.removeAll { $0.isMinimized || $0.isHidden }
            cross.removeAll { $0.isMinimized || $0.isHidden }
        }
        // A game Switch hid still needs a way back when the filter removes its last window (#228).
        for row in hiddenApps where !active.contains(where: { $0.pid == row.pid })
            && !cross.contains(where: { $0.pid == row.pid }) {
            active.append(row)
        }
    }

    /// An untitled row shows the app name until Accessibility supplies its title.
    static func excludes(_ window: WindowInfo, matching terms: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        let label = (window.title.isEmpty ? window.appName : window.title).lowercased()
        return terms.contains { label.contains($0) }
    }

    /// `windows` narrowed and ranked by `filter`; all of them, in order, when the filter is empty.
    /// `normalize` is `norm` or a cached copy of it, for the app names and titles.
    static func ranked(_ windows: [WindowInfo], by filter: String, normalize: (String) -> String = WindowFilter.norm) -> [WindowInfo] {
        let q = norm(filter)
        guard !q.isEmpty else { return windows }
        let scored: [(WindowInfo, Bool, Int)] = windows.compactMap { w in
            if let a = fuzzyScore(pattern: q, target: normalize(w.appName)) { return (w, true, a) }
            return fuzzyScore(pattern: q, target: normalize(w.title)).map { (w, false, $0) }
        }
        // App-name matches before title-only ones, each by its own score; titles change, app names are muscle memory (#205).
        return scored.sorted { $0.1 != $1.1 ? $0.1 : $0.2 > $1.2 }.map { $0.0 }
    }

    /// The filter arrives as layout characters, so no IME composes it (#89). Romanize both sides instead:
    /// "memo" finds メモ, "weixin" finds 微信, "cafe" finds Café. Kanji romanize with Mandarin readings.
    static func norm(_ s: String) -> String {
        (s.applyingTransform(.toLatin, reverse: false) ?? s)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func fuzzyScore(pattern: String, target: String) -> Int? {
        let pat = Array(pattern)
        let tgt = Array(target)
        var score = 0
        var patIdx = 0
        var lastMatch = -1
        for (i, c) in tgt.enumerated() {
            guard patIdx < pat.count else { break }
            if c == pat[patIdx] {
                score += 1
                if lastMatch == i - 1 { score += 5 }
                if i == 0 || !tgt[i - 1].isLetter { score += 3 }
                lastMatch = i
                patIdx += 1
            }
        }
        return patIdx == pat.count ? score : nil
    }
}
