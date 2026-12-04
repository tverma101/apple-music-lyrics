import AppKit
import XCTest
@testable import AppleMusicLyrics

final class MenuBarHighlightTests: XCTestCase {
    func testLineTimedHighlightRendersInOriginalMode() throws {
        try verifyHighlight(mode: "original")
    }

    func testLineTimedHighlightRendersWhenTranslationIsMissing() throws {
        try verifyHighlight(mode: "english")
    }

    func testTruncatedLineTimedHighlightKeepsUnicodeTimingSegment() throws {
        // An emoji at the truncation point occupies more UTF-16 units than
        // the ellipsis that replaces it.
        let text = String(repeating: "hello ", count: 18) + "overthere👋 extra"
        try verifyHighlight(mode: "original", text: text)
    }

    private func verifyHighlight(mode: String, text: String = "Hello there my friend") throws {
        let defaults = UserDefaults.standard
        let modeKey = "menuBarLyrics.mode"
        let sweepKey = "menuBarLyrics.sweep"
        let previousMode = defaults.object(forKey: modeKey)
        let previousSweep = defaults.object(forKey: sweepKey)
        defer {
            defaults.set(previousMode, forKey: modeKey)
            defaults.set(previousSweep, forKey: sweepKey)
        }
        defaults.set(mode, forKey: modeKey)
        defaults.set(true, forKey: sweepKey)
        let controller = MenuBarController()
        let view = try XCTUnwrap(
            Mirror(reflecting: controller).children.first { $0.label == "karaokeTitleView" }?.value as? NSView
        )
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
        view.appearance = NSAppearance(named: .darkAqua)
        let line = LyricLine(time: 1, text: text)
        let document = LyricsDocument(
            lines: [line, LyricLine(time: 11, text: "Next")],
            plainText: nil, source: "test", isSynced: true, wordTiming: .none
        )
        func track(_ time: Double) -> TrackInfo {
            TrackInfo(title: "Track", artist: "Artist", album: "", duration: 20, position: time, state: .paused)
        }
        func image() throws -> Data {
            let layer = try XCTUnwrap(view.layer)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = try XCTUnwrap(
                CGContext(
                    data: nil,
                    width: 400,
                    height: 56,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            )
            context.scaleBy(x: 2, y: 2)
            layer.render(in: context)
            let cgImage = try XCTUnwrap(context.makeImage())
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = NSSize(width: 200, height: 28)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        controller.updateKaraokeProgress(track: track(1.2), lyrics: document)
        let early = try image()
        let mask = try XCTUnwrap(view.layer?.sublayers?.last?.sublayers?.last?.mask)
        let earlyWidth = mask.bounds.width
        controller.updateKaraokeProgress(track: track(9), lyrics: document)
        let late = try image()
        XCTAssertGreaterThan(mask.bounds.width, earlyWidth)
        XCTAssertNotEqual(early, late, "Rendered highlight must change with position")
        let item = try XCTUnwrap(
            Mirror(reflecting: controller).children.first { $0.label == "statusItem" }?.value as? NSStatusItem
        )
        XCTAssertTrue(item.button?.accessibilityLabel()?.hasPrefix("⏸ " + text.prefix(10)) == true)
    }

    func testEstimatedTimingPreservesExistingWordsAndCapsLastLine() {
        let exact = LyricLine(time: 2, text: "Exact", words: [LyricWord(text: "Exact", start: 2, end: 3)])
        let last = LyricLine(time: 12, text: "Last", translation: "Final")
        let document = LyricsDocument(
            lines: [exact, last], plainText: nil, source: "test", isSynced: true, wordTiming: .exact
        )
        XCTAssertEqual(MenuBarController.lineWithEstimatedTiming(exact, in: document, at: 0, duration: 30), exact)
        let estimated = MenuBarController.lineWithEstimatedTiming(last, in: document, at: 1, duration: 14)
        XCTAssertEqual(estimated.words, [LyricWord(text: "Last", start: 12, end: 14)])
        XCTAssertEqual(estimated.translation, "Final")
    }
}
