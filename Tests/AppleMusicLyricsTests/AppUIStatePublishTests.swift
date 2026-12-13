import Combine
import XCTest
@testable import AppleMusicLyrics

private final class ChangeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class AppUIStatePublishTests: XCTestCase {
    @MainActor
    func testReapplyingSameStatusDoesNotRepublish() {
        let state = AppUIState()
        let counter = ChangeCounter()
        let cancellable = state.objectWillChange.sink { _ in counter.increment() }
        defer { cancellable.cancel() }

        state.apply(status: .idle)
        let afterIdle = counter.value

        state.apply(status: .stopped)
        XCTAssertGreaterThan(counter.value, afterIdle, "a changed status should publish")
        let afterStopped = counter.value

        state.apply(status: .stopped)
        XCTAssertEqual(counter.value, afterStopped, "an unchanged status should not republish")
    }
}
