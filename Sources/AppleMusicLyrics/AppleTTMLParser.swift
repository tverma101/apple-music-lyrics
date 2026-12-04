import Foundation

struct ParsedAppleTTML: Equatable {
    let lines: [LyricLine]
    let wordTiming: WordTimingQuality
}

enum AppleTTMLParser {
    static func parse(
        _ content: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) throws -> ParsedAppleTTML {
        try RustLyricsBackend.parseTTML(content, preferredLanguages: preferredLanguages)
    }

    enum ParseError: Error {
        case invalidDocument
    }
}
