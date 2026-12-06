import CRustBackend
import Foundation

/// Copies borrowed Rust results into the app's existing Swift model types.
enum RustLyricsBackend {
    struct CacheError: LocalizedError {
        let message: String

        var errorDescription: String? { message }
    }

    private final class Lines {
        var values: [LyricLine] = []
    }

    private final class Bytes {
        var value: String?
    }

    private final class RowIndices {
        var values: [Int] = []
    }

    private final class TranslationRows {
        var values: [String: String] = [:]
    }

    private final class UTF8Storage {
        private var strings: [NSData] = []

        func store(_ value: String?) -> AMLBytes {
            guard let value else { return AMLBytes(bytes: nil, length: 0) }
            let data = Data(value.utf8) as NSData
            strings.append(data)
            return AMLBytes(bytes: data.bytes.assumingMemoryBound(to: UInt8.self), length: data.length)
        }
    }

    private final class CacheVisitor {
        let visit: (Bool, UnsafeRawBufferPointer) -> Bool
        var error: String?

        init(visit: @escaping (Bool, UnsafeRawBufferPointer) -> Bool) {
            self.visit = visit
        }
    }

    private static let appendLine: AMLLineCallback = { context, pointer in
        let output = Unmanaged<Lines>.fromOpaque(context!).takeUnretainedValue()
        let line = pointer!.pointee
        let words = UnsafeBufferPointer(start: line.words, count: line.word_count).map {
            LyricWord(text: decode($0.text), start: $0.start, end: $0.end)
        }
        output.values.append(
            LyricLine(
                time: line.time,
                text: decode(line.text),
                words: words,
                translation: line.translation.bytes.map { _ in decode(line.translation) },
                transliteration: line.transliteration.bytes.map { _ in decode(line.transliteration) }
            )
        )
    }

    private static let receiveText: AMLBytesCallback = { context, value in
        Unmanaged<Bytes>.fromOpaque(context!).takeUnretainedValue().value = decode(value)
    }

    static func parseTTML(_ content: String, preferredLanguages: [String]) throws -> ParsedAppleTTML {
        let output = Lines()
        var timed = false
        let valid = withExtendedLifetime(output) {
            withBytes(content) { input in
                withBytes(preferredLanguages.joined(separator: "\n")) { languages in
                    aml_parse_ttml(input, languages, Unmanaged.passUnretained(output).toOpaque(), appendLine, &timed)
                }
            }
        }
        guard valid else { throw AppleTTMLParser.ParseError.invalidDocument }
        return ParsedAppleTTML(lines: output.values, wordTiming: timed ? .exact : .none)
    }

    static func parseLRC(_ content: String) -> [LyricLine] {
        let output = Lines()
        withExtendedLifetime(output) {
            withBytes(content) {
                aml_parse_lrc($0, Unmanaged.passUnretained(output).toOpaque(), appendLine)
            }
        }
        return output.values
    }

    static func ttmlLanguage(_ content: String) -> String? {
        let output = Bytes()
        withExtendedLifetime(output) {
            withBytes(content) { input in
                aml_ttml_language(input, Unmanaged.passUnretained(output).toOpaque(), receiveText)
            }
        }
        return output.value
    }

    /// The payload is valid only during the visit. Return false to stop the scan.
    static func visitCacheRows(
        at url: URL,
        limit: UInt32,
        visit: (Bool, UnsafeRawBufferPointer) -> Bool
    ) throws {
        try withoutActuallyEscaping(visit) { visit in
            let visitor = CacheVisitor(visit: visit)
            let valid = withExtendedLifetime(visitor) {
                url.withUnsafeFileSystemRepresentation { path in
                    guard let path else { return false }
                    return aml_query_cache(
                        path, limit, Unmanaged.passUnretained(visitor).toOpaque(),
                        { context, isFile, payload in
                            let visitor = Unmanaged<CacheVisitor>.fromOpaque(context!).takeUnretainedValue()
                            return visitor.visit(
                                isFile,
                                UnsafeRawBufferPointer(start: payload.bytes, count: payload.length)
                            )
                        },
                        { context, error in
                            Unmanaged<CacheVisitor>.fromOpaque(context!).takeUnretainedValue().error =
                                RustLyricsBackend.decode(error)
                        }
                    )
                }
            }
            guard valid else { throw CacheError(message: visitor.error ?? "Invalid cache database path") }
        }
    }

    static func export(
        _ lyrics: LyricsDocument,
        track: TrackInfo?,
        format: LyricsExportFormat,
        options: LyricsExportOptions
    ) -> String {
        let storage = UTF8Storage()
        let output = Bytes()
        var metadata = AMLTrack(
            title: storage.store(track?.title),
            artist: storage.store(track?.artist),
            album: storage.store(track?.album),
            duration: track?.duration ?? 0
        )
        let plainText = storage.store(lyrics.plainText)
        let words = lyrics.lines.flatMap { line in
            line.words.map { AMLWord(text: storage.store($0.text), start: $0.start, end: $0.end) }
        }
        withExtendedLifetime((storage, output)) {
            words.withUnsafeBufferPointer { wordBuffer in
                var wordIndex = 0
                let lines = lyrics.lines.map { line in
                    defer { wordIndex += line.words.count }
                    return AMLLine(
                        time: line.time,
                        text: storage.store(line.text),
                        words: line.words.isEmpty ? nil : wordBuffer.baseAddress?.advanced(by: wordIndex),
                        word_count: line.words.count,
                        translation: storage.store(line.translation),
                        transliteration: storage.store(line.transliteration)
                    )
                }
                lines.withUnsafeBufferPointer {
                    aml_export_lyrics(
                        $0.baseAddress, $0.count, plainText, &metadata, UInt32(format.rawValue),
                        options.includeTranslation, options.includeTransliteration,
                        Unmanaged.passUnretained(output).toOpaque(), receiveText
                    )
                }
            }
        }
        return output.value ?? ""
    }

    static func exportTimestamp(_ time: TimeInterval, srt: Bool) -> String {
        let output = Bytes()
        withExtendedLifetime(output) {
            aml_export_timestamp(time, srt, Unmanaged.passUnretained(output).toOpaque(), receiveText)
        }
        return output.value ?? ""
    }

    static func parseTranslationRows(_ text: String) -> [String: String] {
        let output = TranslationRows()
        withExtendedLifetime(output) {
            withBytes(text) { input in
                aml_parse_translation_rows(input, Unmanaged.passUnretained(output).toOpaque()) { context, original, translation in
                    let output = Unmanaged<TranslationRows>.fromOpaque(context!).takeUnretainedValue()
                    let key = UserLyricsStore.normalizeKey(RustLyricsBackend.decode(original))
                    if !key.isEmpty {
                        output.values[key] = RustLyricsBackend.decode(translation)
                    }
                }
            }
        }
        return output.values
    }

    static func translationCover(tokens: [String], rows: [[String]]) -> [Int] {
        let storage = UTF8Storage()
        let output = RowIndices()
        let text = tokens.map { storage.store($0) }
        let rowTokens = rows.flatMap { row in row.map { storage.store($0) } }
        withExtendedLifetime((storage, output)) {
            text.withUnsafeBufferPointer { textBuffer in
                rowTokens.withUnsafeBufferPointer { rowBuffer in
                    var offset = 0
                    let lists = rows.map { row in
                        defer { offset += row.count }
                        return AMLTokenList(tokens: rowBuffer.baseAddress?.advanced(by: offset), count: row.count)
                    }
                    lists.withUnsafeBufferPointer {
                        aml_translation_cover(
                            AMLTokenList(tokens: textBuffer.baseAddress, count: textBuffer.count),
                            $0.baseAddress, $0.count, Unmanaged.passUnretained(output).toOpaque()
                        ) { context, index in
                            Unmanaged<RowIndices>.fromOpaque(context!).takeUnretainedValue().values.append(index)
                        }
                    }
                }
            }
        }
        return output.values
    }

    private static func withBytes<Result>(_ value: String, _ body: (AMLBytes) -> Result) -> Result {
        var value = value
        return value.withUTF8 { buffer in
            body(AMLBytes(bytes: buffer.baseAddress, length: buffer.count))
        }
    }

    private static func decode(_ value: AMLBytes) -> String {
        String(decoding: UnsafeBufferPointer(start: value.bytes, count: value.length), as: UTF8.self)
    }
}
