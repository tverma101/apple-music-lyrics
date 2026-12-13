import CRustBackend
import Foundation

/// Reads the catalog responses already downloaded by Music.app. This provider
/// never uses Apple account credentials and never makes a network request.
final class AppleMusicCacheLyricsProvider: @unchecked Sendable {
    private let fileManager: FileManager
    private let cacheDirectory: URL
    private let databaseURL: URL
    private let preferredLanguages: [String]
    private let maximumCandidates = 160
    private let logger = DiagnosticLogger.shared

    /// Fingerprint of the cache contents. NSURLCache writes immutable,
    /// UUID-named files and inserts rows into Cache.db, so either directory
    /// or database modification means new responses may exist. Timestamps
    /// are nanoseconds since the epoch (0 when missing) because
    /// `contentModificationDate` only has one-second precision, which would
    /// miss writes landing in the same second as the previous scan.
    private struct CacheFingerprint: Equatable {
        let databaseModified: Int64
        let walModified: Int64
        let directoryModified: Int64
    }

    private let missLock = NSLock()
    private var lastMiss: (key: String, fingerprint: CacheFingerprint)?

    init(
        fileManager: FileManager = .default,
        cacheDirectory: URL? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) {
        self.fileManager = fileManager
        self.preferredLanguages = preferredLanguages
        let root = cacheDirectory
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/com.apple.Music", isDirectory: true)
        self.cacheDirectory = root.appendingPathComponent("fsCachedData", isDirectory: true)
        self.databaseURL = root.appendingPathComponent("Cache.db")
    }

    func lyrics(for track: TrackInfo, shouldCancel: () -> Bool = { false }) -> LyricsDocument {
        var best: (match: TrackMetadataMatch, song: CatalogSong)?
        var readableCandidates = 0
        var decodedResponses = 0
        var songsExamined = 0
        var decodeFailures = 0

        let metadataMatcher = TrackMetadataMatcher(track: track)
        let decoder = JSONDecoder()
        // Retries for a track with no cached lyrics rescan every response.
        // When neither the database nor the cache directory changed since
        // the last miss for this track, the scan would find the same set.
        let fingerprint = cacheFingerprint()
        let identityKey = track.identityKey
        missLock.lock()
        let miss = lastMiss
        missLock.unlock()
        if let miss, miss.key == identityKey, miss.fingerprint == fingerprint {
            logger.info("Lyrics lookup skipped; cache unchanged; track=\(track.displayName)")
            return .empty
        }
        logger.info(
            "Lyrics lookup started; track=\(track.displayName); duration=\(Int(track.duration.rounded()))"
        )
        func scan(_ data: Data?) -> Bool {
            guard !shouldCancel() else { return false }
            guard let data else { return true }
            readableCandidates += 1
            guard let response = try? decoder.decode(CatalogResponse.self, from: data) else {
                decodeFailures += 1
                return true
            }
            decodedResponses += 1

            for song in response.data {
                guard !shouldCancel() else { return false }
                songsExamined += 1
                guard song.relationships?.syllableLyrics?.data.first?.attributes.ttmlLocalizations != nil,
                      let match = metadataMatcher.match(song.attributes) else {
                    continue
                }
                if best == nil || match.score > best!.match.score {
                    best = (match, song)
                }
            }

            // Exact metadata plus duration is definitive; candidates are newest first.
            return (best?.match.score ?? 0) < 180
        }

        var indexedPaths: Set<URL> = []
        if !shouldCancel() {
            visitIndexedRows { isFile, payload in
                guard !shouldCancel() else { return false }
                if isFile {
                    guard let name = String(bytes: payload, encoding: .utf8),
                          let url = cacheFileURL(named: name) else { return true }
                    indexedPaths.insert(url)
                    return scan(try? Data(contentsOf: url, options: .mappedIfSafe))
                }
                return scan(Data(payload))
            }
        }

        // Scan recent files only if the index did not settle the lookup.
        if (best?.match.score ?? 0) < 180, !shouldCancel() {
            for url in recentFiles(shouldCancel: shouldCancel) where !indexedPaths.contains(url) {
                guard !shouldCancel(), scan(try? Data(contentsOf: url, options: .mappedIfSafe)) else { break }
            }
        }
        if shouldCancel() {
            logger.info("Lyrics lookup cancelled before completion")
            return .empty
        }

        logger.info(
            "Lyrics cache scan finished; readable=\(readableCandidates); decoded=\(decodedResponses); "
                + "decodeFailures=\(decodeFailures); songs=\(songsExamined); "
                + "bestScore=\(best?.match.score ?? 0)"
        )
        guard let song = best?.song else {
            logger.warning("No matching cached lyrics response found")
            missLock.lock()
            lastMiss = (identityKey, fingerprint)
            missLock.unlock()
            return .empty
        }
        missLock.lock()
        if lastMiss?.key == identityKey { lastMiss = nil }
        missLock.unlock()
        if let match = best?.match {
            logger.info("Lyrics metadata matched; evidence=\(match.evidence)")
        }
        guard let rawTTML = song.relationships?.syllableLyrics?.data.first?.attributes.ttmlLocalizations,
              let selection = localizedTTML(from: rawTTML) else {
            logger.warning("Matching response has an unsupported or empty ttmlLocalizations value")
            return .empty
        }
        logger.info("Lyrics localization selected; locale=\(selection.locale ?? "unlabeled")")
        let parsed: ParsedAppleTTML
        do {
            parsed = try AppleTTMLParser.parse(selection.primaryTTML)
        } catch {
            logger.error("TTML parsing failed: \(error.localizedDescription)")
            return .empty
        }
        guard !parsed.lines.isEmpty else {
            logger.warning("TTML parsed successfully but contained no lyric lines")
            return .empty
        }
        let enrichedLines = enrich(
            parsed.lines,
            with: selection.alternatives
        )
        let translatedCount = enrichedLines.filter { $0.translation != nil }.count
        let transliteratedCount = enrichedLines.filter { $0.transliteration != nil }.count
        logger.info(
            "Lyrics loaded; lines=\(parsed.lines.count); wordTiming=\(parsed.wordTiming.rawValue); "
                + "translations=\(translatedCount); transliterations=\(transliteratedCount)"
        )

        return LyricsDocument(
            lines: enrichedLines,
            plainText: enrichedLines.map(\.text).joined(separator: "\n"),
            source: "Apple Music",
            isSynced: true,
            wordTiming: parsed.wordTiming,
            artworkURL: song.attributes.artwork?.resolvedURL
        )
    }

    // MARK: - Cache index

    private func cacheFingerprint() -> CacheFingerprint {
        func stamp(_ path: String) -> Int64 {
            var info = stat()
            guard stat(path, &info) == 0 else { return 0 }
            return Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        }
        return CacheFingerprint(
            databaseModified: stamp(databaseURL.path),
            walModified: stamp(databaseURL.path + "-wal"),
            directoryModified: stamp(cacheDirectory.path)
        )
    }

    private func recentFiles(shouldCancel: () -> Bool) -> [URL] {
        // The index can contain stale paths after a Music or macOS update.
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            logger.warning("Cache data directory is unavailable; path=\(cacheDirectory.path)")
            return []
        }

        var files: [(url: URL, modifiedAt: Date)] = []
        for case let url as URL in urls {
            guard !shouldCancel() else { return [] }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            files.append((url, values.contentModificationDate ?? .distantPast))
        }
        files.sort { $0.modifiedAt > $1.modifiedAt }
        return files.prefix(maximumCandidates).map(\.url)
    }

    private func visitIndexedRows(_ visit: (Bool, UnsafeRawBufferPointer) -> Bool) {
        guard fileManager.isReadableFile(atPath: databaseURL.path) else {
            logger.warning("Cache database is unavailable")
            return
        }

        do {
            try RustLyricsBackend.visitCacheRows(at: databaseURL, limit: UInt32(maximumCandidates), visit: visit)
        } catch {
            logger.error("Cache database query failed: \(error.localizedDescription)")
        }
    }

    private func cacheFileURL(named name: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        guard name.count == 36,
              name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        let url = cacheDirectory.appendingPathComponent(name, isDirectory: false)
        return fileManager.isReadableFile(atPath: url.path) ? url : nil
    }

    private func localizedTTML(from value: TTMLLocalizations) -> LocalizedTTMLSelection? {
        let localizations: [String: String]
        switch value {
        case .ttml(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("<") {
                let locale = RustLyricsBackend.ttmlLanguage(trimmed)
                let normalized = locale.map {
                    LyricsLocaleMatcher.normalizeChineseScript(
                        in: trimmed,
                        selectedLocale: $0,
                        preferredLanguages: preferredLanguages
                    )
                } ?? trimmed
                return LocalizedTTMLSelection(
                    primaryTTML: normalized,
                    locale: locale,
                    alternatives: []
                )
            }
            guard let data = trimmed.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                return nil
            }
            localizations = decoded
        case .localized(let values):
            localizations = values
        }
        let selectedKey = LyricsLocaleMatcher.bestKey(
            in: localizations.keys,
            preferredLanguages: preferredLanguages
        )
        guard let key = selectedKey ?? localizations.keys.sorted().first,
              let primary = localizations[key] else { return nil }
        let normalizedPrimary = LyricsLocaleMatcher.normalizeChineseScript(
            in: primary,
            selectedLocale: key,
            preferredLanguages: preferredLanguages
        )
        let alternatives = localizations
            .filter { $0.key != key && $0.value != primary }
            .sorted { $0.key < $1.key }
            .map { LocalizedTTMLAlternative(locale: $0.key, ttml: $0.value) }
        return LocalizedTTMLSelection(
            primaryTTML: normalizedPrimary,
            locale: key,
            alternatives: alternatives
        )
    }

    private func enrich(
        _ primaryLines: [LyricLine],
        with alternatives: [LocalizedTTMLAlternative]
    ) -> [LyricLine] {
        var translations: [Int: String] = [:]
        var transliterations: [Int: String] = [:]

        for alternative in alternatives {
            guard let parsed = try? AppleTTMLParser.parse(alternative.ttml) else { continue }
            let normalizedLocale = alternative.locale.lowercased()
            let isTransliteration = normalizedLocale.contains("latn")
                || normalizedLocale.contains("roman")
                || normalizedLocale.contains("translit")

            for (alternativeIndex, alternativeLine) in parsed.lines.enumerated() {
                let index: Int?
                if alternativeIndex < primaryLines.count,
                   abs(primaryLines[alternativeIndex].time - alternativeLine.time) <= 1 {
                    index = alternativeIndex
                } else {
                    index = primaryLines.indices.min {
                        abs(primaryLines[$0].time - alternativeLine.time)
                            < abs(primaryLines[$1].time - alternativeLine.time)
                    }
                }
                guard let index,
                      abs(primaryLines[index].time - alternativeLine.time) <= 1,
                      primaryLines[index].text != alternativeLine.text else { continue }
                if isTransliteration {
                    transliterations[index, default: alternativeLine.text] = alternativeLine.text
                } else if translations[index] == nil {
                    translations[index] = alternativeLine.text
                }
            }
        }

        return primaryLines.enumerated().map { index, line in
            LyricLine(
                time: line.time,
                text: line.text,
                words: line.words,
                translation: line.translation ?? translations[index],
                transliteration: line.transliteration ?? transliterations[index]
            )
        }
    }
}

private struct TrackMetadataMatch {
    let score: Int
    let evidence: String
}

private struct TrackMetadataMatcher {
    let track: TrackInfo
    let wantedTitle: ComparableMetadataText
    let wantedArtist: ComparableMetadataText
    let wantedAlbum: ComparableMetadataText

    init(track: TrackInfo) {
        self.track = track
        wantedTitle = ComparableMetadataText(track.title)
        wantedArtist = ComparableMetadataText(track.artist)
        wantedAlbum = ComparableMetadataText(track.album)
    }

    func match(_ song: CatalogSongAttributes) -> TrackMetadataMatch? {
        let candidateTitle = ComparableMetadataText(song.name)
        let titleMatch = wantedTitle.match(candidateTitle)
        guard titleMatch != .none else { return nil }

        let durationDifference: TimeInterval? = {
            guard track.duration > 0,
                  let duration = song.durationInMillis,
                  duration > 0 else { return nil }
            return abs(Double(duration) / 1000 - track.duration)
        }()
        if let durationDifference, durationDifference > 12 { return nil }

        let candidateArtist = ComparableMetadataText(song.artistName)
        let artistMatch = wantedArtist.match(candidateArtist)
        let artistMissing = wantedArtist.isEmpty || candidateArtist.isEmpty
        let localizedArtist = wantedArtist.usesDifferentWritingSystem(from: candidateArtist)
        let artistIsTrusted = artistMatch.isStrongIdentity

        let candidateAlbum = ComparableMetadataText(song.albumName ?? "")
        let albumMatch = wantedAlbum.match(candidateAlbum)
        let score = aml_catalog_score(
            titleMatch.rawValue, artistMatch.rawValue, albumMatch.rawValue,
            durationDifference ?? .nan, artistMissing, localizedArtist
        )
        guard score > 0 else { return nil }

        let durationEvidence = durationDifference.map {
            String(format: "%.1fs", $0)
        } ?? "unavailable"
        let artistEvidence = artistIsTrusted
            ? artistMatch.label
            : (localizedArtist ? "localized-writing-system" : "missing")
        return TrackMetadataMatch(
            score: Int(score),
            evidence: "title=\(titleMatch.label); artist=\(artistEvidence); "
                + "album=\(albumMatch.label); durationDelta=\(durationEvidence)"
        )
    }
}

private enum MetadataTextMatch: UInt32 {
    case none = 0
    case exact = 1
    case canonical = 2
    case transliterated = 3
    case contained = 4

    var label: String {
        switch self {
        case .exact: return "exact"
        case .canonical: return "cjk-canonical"
        case .transliterated: return "transliterated"
        case .contained: return "contained"
        case .none: return "none"
        }
    }

    var isStrongIdentity: Bool {
        switch self {
        case .exact, .canonical, .transliterated: return true
        case .contained, .none: return false
        }
    }
}

private struct ComparableMetadataText {
    private static let cjkCanonicalTransform = StringTransform("Traditional-Simplified")

    let surface: String
    let cjkCanonical: String
    let transliterated: String
    let containsCJK: Bool
    let containsASCIILatin: Bool

    var isEmpty: Bool { surface.isEmpty }

    init(_ value: String) {
        // For pure ASCII the script transforms below are identities and the
        // folds reduce to lowercasing alphanumerics, so skip the ICU work.
        // This runs for every candidate song in every cached response.
        if value.unicodeScalars.allSatisfy({ $0.value < 128 }) {
            let compacted = String(
                value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            )
            surface = compacted
            cjkCanonical = compacted
            transliterated = compacted
        } else {
            surface = Self.compact(value, stripsDiacritics: true)
            let canonical = value.applyingTransform(Self.cjkCanonicalTransform, reverse: false) ?? value
            cjkCanonical = Self.compact(canonical, stripsDiacritics: true)
            let latin = canonical.applyingTransform(.toLatin, reverse: false) ?? canonical
            transliterated = Self.compact(latin, stripsDiacritics: false)
        }
        containsCJK = value.unicodeScalars.contains { Self.isCJK($0.value) }
        containsASCIILatin = value.unicodeScalars.contains {
            (65...90).contains($0.value) || (97...122).contains($0.value)
        }
    }

    func match(_ other: ComparableMetadataText) -> MetadataTextMatch {
        guard !isEmpty, !other.isEmpty else { return .none }
        if surface == other.surface { return .exact }
        if cjkCanonical == other.cjkCanonical { return .canonical }
        let bothUseCJK = containsCJK && other.containsCJK
        if !bothUseCJK,
           !transliterated.isEmpty,
           transliterated == other.transliterated {
            return .transliterated
        }
        if Self.containsEitherDirection(surface, other.surface)
            || Self.containsEitherDirection(cjkCanonical, other.cjkCanonical)
            || (!bothUseCJK
                && Self.containsEitherDirection(transliterated, other.transliterated)) {
            return .contained
        }
        return .none
    }

    func usesDifferentWritingSystem(from other: ComparableMetadataText) -> Bool {
        (containsCJK && other.containsASCIILatin)
            || (containsASCIILatin && other.containsCJK)
    }

    private static func containsEitherDirection(_ lhs: String, _ rhs: String) -> Bool {
        min(lhs.count, rhs.count) >= 3 && (lhs.contains(rhs) || rhs.contains(lhs))
    }

    private static func compact(_ value: String, stripsDiacritics: Bool) -> String {
        var options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
        if stripsDiacritics { options.insert(.diacriticInsensitive) }
        let folded = value.folding(options: options, locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func isCJK(_ value: UInt32) -> Bool {
        (0x3400...0x4DBF).contains(value)
            || (0x4E00...0x9FFF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0x20000...0x323AF).contains(value)
    }
}

private struct LocalizedTTMLSelection {
    let primaryTTML: String
    let locale: String?
    let alternatives: [LocalizedTTMLAlternative]

    init(
        primaryTTML: String,
        locale: String? = nil,
        alternatives: [LocalizedTTMLAlternative]
    ) {
        self.primaryTTML = primaryTTML
        self.locale = locale
        self.alternatives = alternatives
    }
}

private enum LyricsLocaleMatcher {
    private static let traditionalToSimplified = StringTransform("Traditional-Simplified")
    private static let simplifiedToTraditional = StringTransform("Simplified-Traditional")

    static func bestKey<S: Sequence>(
        in keys: S,
        preferredLanguages: [String]
    ) -> String? where S.Element == String {
        let sortedKeys = keys.sorted()
        let candidates = sortedKeys.map { ($0, LanguageTag($0)) }

        for preferredIdentifier in preferredLanguages {
            let preferred = LanguageTag(preferredIdentifier)
            guard !preferred.language.isEmpty else { continue }
            let matches = candidates.compactMap { key, candidate -> (String, Int)? in
                guard candidate.language == preferred.language else { return nil }
                return (key, score(candidate, against: preferred))
            }
            if let best = matches.max(by: {
                $0.1 == $1.1 ? $0.0 > $1.0 : $0.1 < $1.1
            }) {
                return best.0
            }
        }
        return nil
    }

    static func normalizeChineseScript(
        in ttml: String,
        selectedLocale: String,
        preferredLanguages: [String]
    ) -> String {
        let selected = LanguageTag(selectedLocale)
        guard selected.language == "zh",
              let preferred = preferredLanguages
                .map(LanguageTag.init)
                .first(where: { $0.language == "zh" }),
              let script = preferred.inferredChineseScript else { return ttml }

        let transform = script == "hans"
            ? traditionalToSimplified
            : simplifiedToTraditional
        return ttml.applyingTransform(transform, reverse: false) ?? ttml
    }

    private static func score(_ candidate: LanguageTag, against preferred: LanguageTag) -> Int {
        if candidate.normalized == preferred.normalized { return 1_000 }

        var score = 100
        let preferredScript = preferred.inferredChineseScript ?? preferred.script
        let candidateScript = candidate.inferredChineseScript ?? candidate.script
        if let preferredScript {
            if candidateScript == preferredScript {
                score += 300
            } else if candidateScript == nil {
                score += 100
            } else {
                score -= 300
            }
        } else if candidateScript == nil {
            score += 100
        }
        if let preferredRegion = preferred.region, candidate.region == preferredRegion {
            score += 40
        }
        return score
    }

    private struct LanguageTag {
        let normalized: String
        let language: String
        let script: String?
        let region: String?

        init(_ identifier: String) {
            normalized = identifier.replacingOccurrences(of: "_", with: "-").lowercased()
            let parts = normalized.split(separator: "-").map(String.init)
            language = parts.first ?? ""
            script = parts.dropFirst().first {
                $0.count == 4 && $0.allSatisfy(\.isLetter)
            }
            region = parts.dropFirst().first {
                ($0.count == 2 && $0.allSatisfy(\.isLetter))
                    || ($0.count == 3 && $0.allSatisfy(\.isNumber))
            }
        }

        var inferredChineseScript: String? {
            guard language == "zh" else { return nil }
            if script == "hans" || script == "hant" { return script }
            switch region {
            case "cn", "sg", "my": return "hans"
            case "tw", "hk", "mo": return "hant"
            default: return nil
            }
        }
    }
}

private struct LocalizedTTMLAlternative {
    let locale: String
    let ttml: String
}

private struct CatalogResponse: Decodable {
    let data: [CatalogSong]
}

private struct CatalogSong: Decodable {
    let attributes: CatalogSongAttributes
    let relationships: CatalogRelationships?
}

private struct CatalogSongAttributes: Decodable {
    let name: String
    let artistName: String
    let albumName: String?
    let durationInMillis: Int?
    let artwork: CatalogArtwork?
}

private struct CatalogArtwork: Decodable {
    let url: String

    var resolvedURL: URL? {
        URL(
            string: url
                .replacingOccurrences(of: "{w}", with: "320")
                .replacingOccurrences(of: "{h}", with: "320")
                .replacingOccurrences(of: "{c}", with: "bb")
                .replacingOccurrences(of: "{f}", with: "jpg")
        )
    }
}

private struct CatalogRelationships: Decodable {
    let syllableLyrics: CatalogRelationship?

    enum CodingKeys: String, CodingKey {
        case syllableLyrics = "syllable-lyrics"
    }
}

private struct CatalogRelationship: Decodable {
    let data: [CatalogLyric]
}

private struct CatalogLyric: Decodable {
    let attributes: CatalogLyricAttributes
}

private struct CatalogLyricAttributes: Decodable {
    let ttmlLocalizations: TTMLLocalizations?
}

private enum TTMLLocalizations: Decodable {
    case ttml(String)
    case localized([String: String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .ttml(value)
        } else {
            self = .localized(try container.decode([String: String].self))
        }
    }
}
