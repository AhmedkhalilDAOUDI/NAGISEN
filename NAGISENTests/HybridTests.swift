import XCTest
@testable import NAGISEN

final class HybridTests: XCTestCase {
    func testDivisionReferencesStaySeparate() {
        let stations = HybridMove.allCases.filter { !$0.onFoot }
        XCTAssertEqual(stations.map(\.goal), [1000, 50, 50, 80, 1000, 200, 100, 100])
        XCTAssertEqual(stations.compactMap { $0.kilograms(.open) }, [152, 103, 24, 20, 6])
        XCTAssertEqual(stations.compactMap { $0.kilograms(.pro) }, [202, 153, 32, 30, 9])
        XCTAssertEqual(HybridMove.wall.unit, "reps")
        XCTAssertEqual(HybridMove.carry.qualifier, " / hand")
    }

    func testUnknownSledIsNeverTreatedAsZero() {
        var entry = HybridSegment(move: .push, amount: 25, seconds: 85, kg: 60)
        XCTAssertTrue(entry.valid)
        XCTAssertNil(entry.totalLoad)
        XCTAssertTrue(entry.actual.contains("plates only"))
        entry.emptySled = 32
        XCTAssertEqual(entry.totalLoad, 92)
        entry.emptySled = -12
        XCTAssertFalse(entry.valid)
    }

    func testRepeatedSegmentsAndSkips() {
        var session = HybridPractice()
        session.log(HybridSegment(move: .run, amount: 400, seconds: 140))
        XCTAssertEqual(session.current, .ski)
        session.log(HybridSegment(move: .ski, skipped: true))
        session.log(HybridSegment(move: .walk, amount: 250, seconds: 120))
        XCTAssertEqual(session.current, .push)
        session.log(HybridSegment(move: .carry, amount: 50, seconds: 42, kg: 16))
        session.log(HybridSegment(move: .carry, amount: 50, seconds: 40, kg: 16))
        XCTAssertEqual(session.distance, 650)
        XCTAssertEqual(session.stations, 2)
        XCTAssertEqual(session.duration, 342)
        XCTAssertEqual(session.segments[2].pace, "08:00 /km")
        XCTAssertEqual(session.segments[3].totalLoad, 16)
        var edited = session.segments[0]
        edited.amount = 450
        session.log(edited)
        XCTAssertEqual(session.segments.count, 5)
        XCTAssertEqual(session.distance, 700)
        session.division = .pro
        XCTAssertEqual(session.segments[3].totalLoad, 16)
    }

    func testZoneBoundariesAndMissingData() {
        var s = HybridPractice()
        XCTAssertNil(s.zones)
        XCTAssertNil(s.activeKcal)
        s.log(HybridSegment(move: .run, amount: 200, seconds: 100))
        s.zones = [10, 20, 30, 20, 20]
        XCTAssertTrue(s.valid)
        s.zones = [10, 20, 30, 20, 21]
        XCTAssertFalse(s.valid)
        s.zones = [-1, 1, 2, 3, 4]
        XCTAssertFalse(s.valid)
        s.zones = [1, 2, 3, 4, 5]
        s.activeKcal = -1
        XCTAssertFalse(s.valid)
        s.activeKcal = 0
        XCTAssertTrue(s.valid)
    }

    func testPauseResumeAndResetOnNewSegment() {
        let start = Date.now
        var s = HybridPractice(started: start)
        s.pause(at: start.addingTimeInterval(12.5))
        XCTAssertEqual(s.elapsed(at: start.addingTimeInterval(90)), 12.5)
        s.started = start.addingTimeInterval(100)
        XCTAssertEqual(s.elapsed(at: start.addingTimeInterval(110)), 22.5)
        s.log(HybridSegment(move: .run, amount: 90, seconds: 22))
        XCTAssertEqual(s.elapsed(at: .now), 0)
        XCTAssertNil(s.started)
    }

    func testCalendarWeekExcludesFirstMomentOfNextWeek() throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29)))
        let span = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: day))
        let dates = [span.start.addingTimeInterval(-1), span.start, span.end.addingTimeInterval(-1), span.end]
        let history = dates.map { HybridPractice(date: $0) }
        XCTAssertEqual(HybridPractice.week(history, containing: day, calendar: calendar), Array(history[1...2]))
    }

    @MainActor func testDraftFinishEditDeleteAndReload() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = HybridJournal(directory: folder)
        var s = HybridPractice()
        s.log(HybridSegment(move: .row, amount: 250, seconds: 62))
        s.started = Date.now
        XCTAssertTrue(journal.change { $0.draft = s })
        let reopened = HybridJournal(directory: folder)
        XCTAssertEqual(reopened.archive.draft, s)
        s.resetClock()
        XCTAssertTrue(reopened.save(s, finish: true))
        XCTAssertTrue(reopened.save(s, finish: true))
        XCTAssertNil(reopened.archive.draft)
        XCTAssertEqual(reopened.archive.history.count, 1)
        s.activeKcal = 12
        s.zones = [0, 15, 25, 0, 0]
        XCTAssertTrue(reopened.save(s))
        XCTAssertEqual(HybridJournal(directory: folder).archive.history, [s])
        XCTAssertFalse(reopened.change { $0.history.append(s) })
        XCTAssertEqual(reopened.archive.history, [s])
        XCTAssertTrue(reopened.change { $0.history = [] })
        XCTAssertTrue(HybridJournal(directory: folder).archive.history.isEmpty)
    }

    @MainActor func testDamagedJournalNeverOverwritten() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "practices-v1.json")
        let corrupted = Data("truncated".utf8)
        try corrupted.write(to: file)
        let journal = HybridJournal(directory: folder)
        XCTAssertNotNil(journal.message)
        XCTAssertFalse(journal.change { $0.draft = HybridPractice() })
        XCTAssertEqual(try Data(contentsOf: file), corrupted)
    }

    func testInvalidMeasurementsAndDuplicateIDs() {
        XCTAssertFalse(HybridSegment(move: .wall, amount: 10, seconds: 5, kg: .infinity).valid)
        XCTAssertFalse(HybridSegment(move: .walk, amount: 0, seconds: 10).valid)
        XCTAssertFalse(HybridSegment(move: .row, amount: 10, seconds: 0).valid)
        XCTAssertFalse(HybridSegment(move: .run, amount: 400, seconds: 120, skipped: true).valid)
        let entry = HybridSegment(move: .ski, amount: 500, seconds: 134)
        XCTAssertFalse(HybridPractice(segments: [entry, entry]).valid)
    }

    @MainActor func testReducedMotionKeepsAfterglowStationary() {
        let date = Date(timeIntervalSinceReferenceDate: 2)
        XCTAssertEqual(Afterglow.phase(at: date, reduceMotion: true), 0)
        XCTAssertEqual(Afterglow.phase(at: date.addingTimeInterval(10), reduceMotion: true), 0)
        XCTAssertNotEqual(Afterglow.phase(at: date, reduceMotion: false), 0)
    }

    func testLiveActivityDecodesEarlierStatesAndPausedTimeOnly() throws {
        typealias State = RecordingAttributes.ContentState
        var state = State(timerStart: Date.now, kilometres: 1, pace: "05:00 /km")
        let previous = try JSONEncoder().encode(state)
        XCTAssertNil(try JSONDecoder().decode(State.self, from: previous).timeOnly)
        state.pausedSeconds = 52
        state.timeOnly = true
        state.pace = ""
        state.kilometres = 0
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(state)), state)
    }
}
