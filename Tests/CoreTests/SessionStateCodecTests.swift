import Foundation
import XCTest
@testable import Core

final class SessionStateCodecTests: XCTestCase {
    func testRoundTripPreservesStateAndTimestamps() throws {
        let codec = SessionStateCodec()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(1_200)
        let original = SessionState(
            day: CalendarDay(year: 2026, month: 12, day: 30),
            completedHabits: [.coldShower, .gym, .studyOneHour],
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: end)
        )

        let data = try codec.encode(original)
        let decoded = try codec.decode(data)

        XCTAssertEqual(decoded, original)
    }

    func testDecodeRejectsCorruptedData() {
        let codec = SessionStateCodec()
        let corrupted = Data("{ invalid json".utf8)

        XCTAssertThrowsError(try codec.decode(corrupted))
    }
}
