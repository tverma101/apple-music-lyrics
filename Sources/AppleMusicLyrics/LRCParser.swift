/// Parser for LRC lyric files, including enhanced word tags and translations.
enum LRCParser {
    static func parse(_ text: String) -> [LyricLine] {
        RustLyricsBackend.parseLRC(text)
    }
}
