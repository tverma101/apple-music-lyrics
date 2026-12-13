import AppKit
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class LyricsColumnTests: XCTestCase {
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

    /// Ending a manual scroll clears the scrolling flag while the offset
    /// is still animating back. Rows being browsed must not be released
    /// or hidden until the offset lands, or the column blanks mid-flight.
    func testRowsStayVisibleWhileManualScrollReturnsToTheSungLine() {
        let column = LyricsColumnView(model: ImmersiveLyricsModel())
        column.frame = NSRect(x: 0, y: 0, width: 700, height: 800)
        let items = items(count: 80)
        column.update(state(items, active: 20), animated: false)
        XCTAssertNil(column.rows[60].content)

        var returning = state(items, active: 20)
        returning.manualScrollOffset = -2400
        column.update(returning, animated: false)
        XCTAssertNotNil(column.rows[60].content)
        XCTAssertFalse(column.rows[60].isHidden)
        XCTAssertEqual(column.rows[60].visual.opacity, 0.42, accuracy: 0.001)

        column.update(state(items, active: 20), animated: false)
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
}
