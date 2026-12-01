import Foundation
import UniformTypeIdentifiers

/// File formats supported by lyrics export.
enum LyricsExportFormat: Int, CaseIterable, Sendable {
    /// Standard line-timed LRC.
    case lrc
    /// Enhanced LRC with inline `<mm:ss.xx>` word timestamps.
    case enhancedLRC
    /// SubRip subtitles.
    case srt
    /// Plain text without timestamps.
    case plainText

    var title: String {
        switch self {
        case .lrc: return "LRC (line-timed)"
        case .enhancedLRC: return "LRC (word-timed)"
        case .srt: return "SRT Subtitles"
        case .plainText: return "Plain Text"
        }
    }

    var fileExtension: String {
        switch self {
        case .lrc, .enhancedLRC: return "lrc"
        case .srt: return "srt"
        case .plainText: return "txt"
        }
    }

    var contentType: UTType {
        switch self {
        case .plainText: return .plainText
        default: return UTType(filenameExtension: fileExtension, conformingTo: .plainText) ?? .plainText
        }
    }

    /// Whether the format needs line timestamps.
    var requiresSync: Bool { self != .plainText }

    /// Whether the format needs per-word timings.
    var requiresWordTiming: Bool { self == .enhancedLRC }

    func isAvailable(for lyrics: LyricsDocument) -> Bool {
        if requiresWordTiming { return lyrics.isSynced && lyrics.hasKaraoke }
        if requiresSync { return lyrics.isSynced && !lyrics.lines.isEmpty }
        return !lyrics.lines.isEmpty || !(lyrics.plainText ?? "").isEmpty
    }
}

struct LyricsExportOptions: Equatable, Sendable {
    var includeTranslation = true
    var includeTransliteration = false
}

enum LyricsExporter {
    static func export(
        _ lyrics: LyricsDocument,
        track: TrackInfo?,
        format: LyricsExportFormat,
        options: LyricsExportOptions = LyricsExportOptions()
    ) -> String {
        RustLyricsBackend.export(lyrics, track: track, format: format, options: options)
    }

    /// A filesystem-safe default filename such as `Artist - Title.lrc`.
    static func suggestedFilename(track: TrackInfo?, format: LyricsExportFormat) -> String {
        var base = "Lyrics"
        if let track, !track.title.isEmpty {
            base = track.artist.isEmpty ? track.title : "\(track.artist) - \(track.title)"
        }
        let forbidden = CharacterSet(charactersIn: "/:\\\0")
        let cleaned = base.unicodeScalars
            .map { forbidden.contains($0) ? "_" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "Lyrics" : cleaned).\(format.fileExtension)"
    }

    static func lrcTimestamp(_ time: TimeInterval) -> String {
        RustLyricsBackend.exportTimestamp(time, srt: false)
    }

    static func srtTimestamp(_ time: TimeInterval) -> String {
        RustLyricsBackend.exportTimestamp(time, srt: true)
    }
}
