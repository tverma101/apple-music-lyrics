import XCTest
@testable import AppleMusicLyrics

final class LyricsSourceMergerTests: XCTestCase {
    private func document(_ lines: [LyricLine], source: String = "User file") -> LyricsDocument {
        LyricsDocument(
            lines: lines,
            plainText: lines.map(\.text).joined(separator: "\n"),
            source: source,
            isSynced: true,
            wordTiming: .none
        )
    }

    func testFillsMissingTranslationAndTransliteration() {
        let primary = document([
            LyricLine(time: 1, text: "Bonjour"),
            LyricLine(time: 4, text: "Le monde")
        ])
        let secondary = document([
            LyricLine(time: 1.2, text: "Bonjour", translation: "Hello", transliteration: "bon-zhoor"),
            LyricLine(time: 4.1, text: "Le monde", translation: "The world")
        ], source: "Apple Music")

        let merged = primary.fillingSupplementaryLyrics(from: secondary)

        XCTAssertEqual(merged.lines[0].translation, "Hello")
        XCTAssertEqual(merged.lines[0].transliteration, "bon-zhoor")
        XCTAssertEqual(merged.lines[1].translation, "The world")
        XCTAssertNil(merged.lines[1].transliteration)
        XCTAssertEqual(merged.source, "User file")
        XCTAssertEqual(merged.lines.map(\.time), [1, 4])
    }

    func testKeepsPrimaryTranslationAndText() {
        let words = [LyricWord(text: "Bonjour", start: 1, end: 2)]
        let primary = document([
            LyricLine(time: 1, text: "Bonjour", words: words, translation: "Hi there")
        ])
        let secondary = document([
            LyricLine(time: 1, text: "Bonjour", translation: "Hello", transliteration: "bnjr")
        ], source: "Apple Music")

        let merged = primary.fillingSupplementaryLyrics(from: secondary)

        XCTAssertEqual(merged.lines[0].translation, "Hi there")
        XCTAssertEqual(merged.lines[0].transliteration, "bnjr")
        XCTAssertEqual(merged.lines[0].words, words)
    }

    func testDifferentTextAtSameTimeIsNotFilled() {
        let primary = document([LyricLine(time: 1, text: "Bonjour")])
        let secondary = document([
            LyricLine(time: 1, text: "Something else", translation: "Hello")
        ], source: "Apple Music")

        XCTAssertNil(primary.fillingSupplementaryLyrics(from: secondary).lines[0].translation)
    }

    func testSameTextBeyondHalfASecondIsNotFilled() {
        let primary = document([LyricLine(time: 10, text: "Bonjour")])
        let secondary = document([
            LyricLine(time: 12, text: "Bonjour", translation: "Hello")
        ], source: "Apple Music")

        XCTAssertNil(primary.fillingSupplementaryLyrics(from: secondary).lines[0].translation)
    }

    func testRepeatedTextAlignsToNearestTimestamp() {
        let primary = document([
            LyricLine(time: 10.1, text: "Chorus"),
            LyricLine(time: 59.9, text: "Chorus")
        ])
        let secondary = document([
            LyricLine(time: 10, text: "Chorus", translation: "First chorus"),
            LyricLine(time: 60, text: "Chorus", translation: "Last chorus")
        ], source: "Apple Music")

        let merged = primary.fillingSupplementaryLyrics(from: secondary)

        XCTAssertEqual(merged.lines[0].translation, "First chorus")
        XCTAssertEqual(merged.lines[1].translation, "Last chorus")
    }

    func testUnsyncedDocumentsAreNotCombined() {
        let primary = LyricsDocument(
            lines: [LyricLine(time: 1, text: "Bonjour")],
            plainText: "Bonjour",
            source: "User file",
            isSynced: false,
            wordTiming: .none
        )
        let secondary = document([
            LyricLine(time: 1, text: "Bonjour", translation: "Hello")
        ], source: "Apple Music")

        XCTAssertNil(primary.fillingSupplementaryLyrics(from: secondary).lines[0].translation)
    }
}
