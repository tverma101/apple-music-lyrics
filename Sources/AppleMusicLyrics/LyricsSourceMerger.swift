import Foundation

extension LyricsDocument {
    /// Fills the translations and transliterations this document lacks from
    /// another source (the Apple Music cache). The primary document's text,
    /// timing and provenance are kept verbatim: only a missing `translation`
    /// or `transliteration` is filled, and only from a secondary line with the
    /// same normalized text whose timestamp is within half a second.
    func fillingSupplementaryLyrics(from secondary: LyricsDocument) -> LyricsDocument {
        guard isSynced, secondary.isSynced else { return self }

        var candidates: [String: [LyricLine]] = [:]
        for line in secondary.lines where line.translation != nil || line.transliteration != nil {
            let key = UserLyricsStore.normalizeKey(line.text)
            guard !key.isEmpty else { continue }
            candidates[key, default: []].append(line)
        }
        guard !candidates.isEmpty else { return self }

        let merged = lines.map { line -> LyricLine in
            guard line.translation == nil || line.transliteration == nil else { return line }
            guard let group = candidates[UserLyricsStore.normalizeKey(line.text)] else { return line }
            // Closest timestamp wins; equal distances keep the earliest line.
            let nearest = group.enumerated().min {
                abs($0.element.time - line.time) < abs($1.element.time - line.time)
            }
            guard let match = nearest?.element,
                  abs(match.time - line.time) <= 0.5 else { return line }
            return LyricLine(
                time: line.time,
                text: line.text,
                words: line.words,
                translation: line.translation ?? match.translation,
                transliteration: line.transliteration ?? match.transliteration
            )
        }

        return LyricsDocument(
            lines: merged,
            plainText: plainText,
            source: source,
            isSynced: isSynced,
            wordTiming: wordTiming,
            artworkURL: artworkURL
        )
    }
}
