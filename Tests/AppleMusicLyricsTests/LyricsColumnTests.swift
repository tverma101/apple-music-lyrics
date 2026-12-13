import AppKit
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class LyricsColumnTests: XCTestCase {
    // These tests exercise the animated paths; CI runners may report
    // Reduce Motion as on, which would take the non-animated paths.
    nonisolated override func setUp() {
        super.setUp()
        MotionPreference.override = false
    }

    nonisolated override func tearDown() {
        MotionPreference.override = nil
        super.tearDown()
    }

    private func state(_ items: [LyricDisplayItem], active: Int?) -> LyricsColumnState {
        LyricsColumnState(
            items: items, activeIndex: active, isSynced: true, isUserScrolling: false,
            manualScrollOffset: 0, showTranslation: true, hasExactWordTiming: false, isPlaying: true,
            metrics: LyricsMetrics(fontSize: 36, width: 500), anchorFraction: 0.35
        )
    }

    private func items(count: Int = 12) -> [LyricDisplayItem] {
        (0..<count).map { index in
            LyricDisplayItem(
                id: index,
                kind: .line(LyricLine(time: Double(index) * 3, text: "Ligne numéro \(index)", translation: "Line \(index)")),
                start: Double(index) * 3,
                end: Double(index) * 3 + 3
            )
        }
    }

    func testPlaybackOnlyHostsNearbyRowsAndCanBrowseFarAway() {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items(count: 80)
        column.update(state(items, active: 20), animated: false)
        XCTAssertEqual(column.rows.filter { $0.content != nil }.count, 19)
        XCTAssertNil(column.rows[60].content)

        var browsing = state(items, active: 20)
        browsing.isUserScrolling = true
        browsing.manualScrollOffset = -2400
        column.update(browsing, animated: false)
        XCTAssertNotNil(column.rows[60].content)

        column.update(state(items, active: 60), animated: false)
        XCTAssertTrue(column.rows[60].content?.isActive == true)
        XCTAssertNil(column.rows[20].content)
        XCTAssertEqual(column.rows.filter { $0.content != nil }.count, 19)
    }

    /// Advancing a line moves rows up, and each row's spring starts from
    /// where it was, so it visibly travels upward rather than jumping.
    func testAdvancingLineSpringsRowsUpFromTheirOldPlace() async {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = column
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items()
        column.update(state(items, active: 2), animated: false)
        column.layoutSubtreeIfNeeded()
        // Let the main queue run the column's deferred layout callback.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                continuation.resume()
            }
        }

        let row = column.rows[4]
        let before = row.frame.minY
        let layerBefore = row.layer!.position.y
        column.update(state(items, active: 3), animated: false)
        let after = row.frame.minY
        XCTAssertLessThan(after, before, "rows move up the column")
        // The layer's y runs the same way as the view's.
        let layerAfter = row.layer!.position.y
        XCTAssertEqual(layerAfter - layerBefore, after - before, accuracy: 0.5)

        let springs = (row.layer!.animationKeys() ?? []).compactMap { row.layer!.animation(forKey: $0) as? CASpringAnimation }
        let move = springs.first { $0.keyPath == "position.y" }
        XCTAssertNotNil(move)
        XCTAssertEqual((move?.fromValue as? CGFloat) ?? 0, before - after, accuracy: 0.5)
        XCTAssertEqual(row.visual.opacity, 1)
        // Eight lines on, a row has faded out and ignores clicks.
        let far = column.rows[11]
        XCTAssertEqual(far.visual.opacity, 0)
        XCTAssertNil(far.hitTest(NSPoint(x: far.frame.midX, y: far.frame.midY)))
        XCTAssertGreaterThan(column.rows[2].visual.blur, 0)
        XCTAssertEqual(column.rows[3].visual.blur, 0)
        XCTAssertGreaterThan(column.rows[3].frame.height, 36)
    }

    /// Ending a manual scroll springs the offset back while keeping the
    /// scrolling flag set until the spring settles, because both values
    /// in one animation block would reach the column only as their final
    /// state. Feeding the column the model's real state during the
    /// flight must keep browsed rows hosted and visible; once the flag
    /// clears after landing they are released.
    func testRowsStayVisibleWhileManualScrollReturnsToTheSungLine() async {
        let model = ImmersiveLyricsModel()
        defer { model.deactivate() }
        let lines = (0..<80).map { index in
            LyricLine(time: Double(index) * 3, text: "Ligne numéro \(index)", translation: "Line \(index)")
        }
        let document = LyricsDocument(
            lines: lines, plainText: nil, source: "test", isSynced: true,
            wordTiming: .none, artworkURL: nil
        )
        let track = TrackInfo(
            title: "Song", artist: "Artist", album: "Album", duration: 300,
            position: 60, state: .paused
        )
        model.apply(status: .showing(track: track, lyrics: document, currentLine: ""))
        XCTAssertEqual(model.items.count, 80)
        XCTAssertEqual(model.activeIndex, 20)

        func modelState() -> LyricsColumnState {
            LyricsColumnState(
                items: model.items, activeIndex: model.activeIndex, isSynced: model.isSynced,
                isUserScrolling: model.isUserScrolling, manualScrollOffset: model.manualScrollOffset,
                showTranslation: model.showTranslation, hasExactWordTiming: model.hasExactWordTiming,
                isPlaying: model.isPlaying,
                metrics: LyricsMetrics(fontSize: 36, width: 500), anchorFraction: 0.35
            )
        }

        let column = LyricsColumnView(model: model)
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        column.update(modelState(), animated: false)
        XCTAssertNil(column.rows[60].content)

        model.scroll(by: -2400, limit: -3000 ... 3000)
        column.update(modelState(), animated: false)
        XCTAssertNotNil(column.rows[60].content)
        XCTAssertFalse(column.rows[60].isHidden)

        model.endManualScroll(animated: true)
        XCTAssertEqual(model.manualScrollOffset, 0)
        XCTAssertTrue(model.isUserScrolling, "the flag must stay set while the offset springs back")
        column.update(modelState(), animated: false)
        XCTAssertNotNil(column.rows[60].content, "browsed rows must survive the return flight")
        XCTAssertFalse(column.rows[60].isHidden)
        XCTAssertEqual(column.rows[60].visual.opacity, 0.42, accuracy: 0.001)

        var waited: TimeInterval = 0
        while model.isUserScrolling && waited < 3 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 0.1
        }
        XCTAssertFalse(model.isUserScrolling, "the flag clears once the return spring settles")
        column.update(modelState(), animated: false)
        XCTAssertTrue(column.rows[60].isHidden)
        XCTAssertNil(column.rows[60].content)
    }

    /// A seek across many lines is a cut, not a glide: rows snap to the
    /// new line with their new visuals instead of springing across the
    /// screen from the old line's place.
    func testLargeActiveJumpSnapsRowsInsteadOfSpringingThem() async {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = column
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items()
        column.update(state(items, active: 2), animated: false)
        column.layoutSubtreeIfNeeded()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                continuation.resume()
            }
        }

        let row = column.rows[10]
        let before = row.frame.minY
        column.update(state(items, active: 9), animated: false)
        XCTAssertLessThan(row.frame.minY, before - 300, "the row lands by the new line at once")
        XCTAssertNil(row.layer?.animation(forKey: "move"))
        XCTAssertEqual(row.visual.opacity, 1, accuracy: 0.001)
        XCTAssertEqual(row.visual.blur, 1.4, accuracy: 0.01)
    }

    /// The first update can arrive before the column has any bounds, so
    /// nothing is placed yet. Once layout places the rows, the very next
    /// line change must spring like any other, not snap.
    func testFirstLineChangeAfterLayoutStillSprings() async {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = column
        column.frame = .zero
        let items = items()
        column.update(state(items, active: 2), animated: false)
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        column.layout()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                continuation.resume()
            }
        }

        column.update(state(items, active: 3), animated: false)
        XCTAssertNotNil(
            column.rows[4].layer?.animation(forKey: "move"),
            "the first line change after opening springs like any other"
        )
    }

    /// A non-animated snap (a discontinuous seek here) must drop every
    /// in-flight row animation, or rows stay presented where the stale
    /// animation had taken them instead of at the snapped-to values.
    func testNonAnimatedJumpRemovesInFlightRowAnimations() async {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = column
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items()
        column.update(state(items, active: 2), animated: false)
        column.layoutSubtreeIfNeeded()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                continuation.resume()
            }
        }

        // A normal advance puts move, opacity, blur and scale springs in flight.
        column.update(state(items, active: 3), animated: false)
        XCTAssertNotNil(column.rows[3].layer?.animation(forKey: "move"))
        XCTAssertNotNil(column.rows[3].layer?.animation(forKey: "blur"))
        XCTAssertNotNil(column.rows[3].layer?.animation(forKey: "scale"))
        XCTAssertNotNil(column.rows[10].layer?.animation(forKey: "opacity"))

        column.update(state(items, active: 9), animated: false)
        for index in [2, 3, 10] {
            let layer = column.rows[index].layer
            XCTAssertNil(layer?.animation(forKey: "move"), "row \(index) move")
            XCTAssertNil(layer?.animation(forKey: "opacity"), "row \(index) opacity")
            XCTAssertNil(layer?.animation(forKey: "blur"), "row \(index) blur")
            XCTAssertNil(layer?.animation(forKey: "scale"), "row \(index) scale")
        }
        XCTAssertEqual(column.rows[10].visual.opacity, 1, accuracy: 0.001)
        XCTAssertEqual(column.rows[10].visual.blur, 1.4, accuracy: 0.01)
    }

    /// Interrupting an in-flight move must restart it at once from the
    /// presented offset, not hold it motionless for the cascade delay.
    func testInterruptingMoveSpringRestartsWithoutCascadeDelay() async {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = column
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items()
        column.update(state(items, active: 2), animated: false)
        column.layoutSubtreeIfNeeded()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                continuation.resume()
            }
        }

        let row = column.rows[10]
        column.update(state(items, active: 3), animated: false)
        let first = row.layer?.animation(forKey: "move") as? CASpringAnimation
        XCTAssertNotNil(first)
        XCTAssertGreaterThan(first?.beginTime ?? 0, CACurrentMediaTime() + 0.15,
                             "the first move cascades from the active line")

        column.update(state(items, active: 4), animated: false)
        let replacement = row.layer?.animation(forKey: "move") as? CASpringAnimation
        XCTAssertNotNil(replacement)
        XCTAssertLessThan(replacement?.beginTime ?? .infinity, CACurrentMediaTime() + 0.05,
                          "an interrupted move continues at once instead of freezing for the cascade")
    }

    /// Applying a row visual without animation drops its in-flight
    /// opacity, blur and scale animations, including when the visual
    /// itself is unchanged and only the presentation is mid-flight.
    func testNonAnimatedApplyRemovesInFlightRowAnimations() {
        let row = LyricRowContainer()
        row.frame = NSRect(x: 0, y: 0, width: 200, height: 50)
        let now = CACurrentMediaTime()
        row.apply(LyricRowContainer.Visual(opacity: 0.5, blur: 3, scale: 0.97),
                  hidden: false, animated: true, beginTime: now + 5)
        XCTAssertNotNil(row.layer?.animation(forKey: "opacity"))
        XCTAssertNotNil(row.layer?.animation(forKey: "blur"))
        XCTAssertNotNil(row.layer?.animation(forKey: "scale"))

        row.apply(LyricRowContainer.Visual(opacity: 1, blur: 1, scale: 1),
                  hidden: false, animated: false, beginTime: now)
        XCTAssertNil(row.layer?.animation(forKey: "opacity"))
        XCTAssertNil(row.layer?.animation(forKey: "blur"))
        XCTAssertNil(row.layer?.animation(forKey: "scale"))
        XCTAssertEqual(row.layer?.opacity, 1)
        XCTAssertEqual(row.visual.blur, 1, accuracy: 0.001)

        row.apply(LyricRowContainer.Visual(opacity: 0.25, blur: 2, scale: 0.97),
                  hidden: false, animated: true, beginTime: now + 5)
        row.apply(LyricRowContainer.Visual(opacity: 0.25, blur: 2, scale: 0.97),
                  hidden: false, animated: false, beginTime: now)
        XCTAssertNil(row.layer?.animation(forKey: "opacity"), "unchanged visual still snaps")
        XCTAssertNil(row.layer?.animation(forKey: "blur"))
        XCTAssertNil(row.layer?.animation(forKey: "scale"))
    }
}
