import Foundation
import Combine

enum RaceDivision: String, CaseIterable, Codable {
    case open = "Men’s Open"
    case pro = "Men’s Pro"
}

enum HybridMove: String, CaseIterable, Codable {
    case run = "Run", walk = "Walk", ski = "SkiErg", push = "Sled push", pull = "Sled pull"
    case jumps = "Burpee broad jumps", row = "RowErg", carry = "Farmer’s carry"
    case lunges = "Sandbag lunges", wall = "Wall balls"

    var onFoot: Bool { self == .run || self == .walk }
    var sled: Bool { self == .push || self == .pull }
    var unit: String { self == .wall ? "reps" : "m" }
    var goal: Int {
        switch self {
        case .run, .walk, .ski, .row: 1000
        case .push, .pull: 50
        case .jumps: 80
        case .carry: 200
        case .lunges, .wall: 100
        }
    }

    // HYROX Singles 2026/27, men's references. Sled figures include the sled.
    func kilograms(_ division: RaceDivision) -> Int? {
        let pro = division == .pro
        switch self {
        case .push: return pro ? 202 : 152
        case .pull: return pro ? 153 : 103
        case .carry: return pro ? 32 : 24
        case .lunges: return pro ? 30 : 20
        case .wall: return pro ? 9 : 6
        default: return nil
        }
    }

    var qualifier: String { sled ? " incl. sled" : self == .carry ? " / hand" : "" }
    func reference(_ division: RaceDivision) -> String {
        "\(goal.formatted()) \(unit)" + (onFoot ? " run" : "") +
        (kilograms(division).map { " · \($0) kg\(qualifier)" } ?? "")
    }
}

struct HybridSegment: Codable, Identifiable, Equatable {
    var id = UUID()
    var move: HybridMove
    var amount = 0
    var seconds = 0
    var kg: Double?
    var emptySled: Double?
    var skipped = false

    var totalLoad: Double? {
        guard !skipped, let kg else { return nil }
        if move.sled { return emptySled.map { $0 + kg } }
        return kg
    }

    var valid: Bool {
        if skipped { return amount == 0 && seconds == 0 && kg == nil && emptySled == nil }
        guard (1...1_000_000).contains(amount), (1...86400).contains(seconds) else { return false }
        guard move.kilograms(.open) != nil else { return kg == nil && emptySled == nil }
        guard let kg, (0...2000).contains(kg) else { return false }
        if move.sled { return emptySled.map { $0 > 0 && $0 <= 1000 } ?? true }
        return emptySled == nil
    }

    var actual: String {
        if skipped { return "Skipped" }
        var result = "\(amount.formatted()) \(move.unit)"
        if let totalLoad { result += " · \(totalLoad.formatted()) kg\(move.qualifier)" }
        else if let kg { result += " · \(kg.formatted()) kg plates only" }
        return result
    }
    var pace: String? {
        guard move.onFoot, !skipped, amount > 0 else { return nil }
        return hybridTime(Int((Double(seconds) * 1000 / Double(amount)).rounded())) + " /km"
    }
}

func hybridTime(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

struct HybridPractice: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date.now
    var division: RaceDivision = .open
    var segments: [HybridSegment] = []
    var activeKcal: Int?
    var zones: [Int]?
    var current: HybridMove = .run
    var started: Date?
    var carried: TimeInterval = 0

    var completed: [HybridSegment] { segments.filter { !$0.skipped } }
    var distance: Int { completed.filter { $0.move.onFoot }.reduce(0) { $0 + $1.amount } }
    var stations: Int { completed.filter { !$0.move.onFoot }.count }
    var duration: Int { completed.reduce(0) { $0 + $1.seconds } }
    var valid: Bool {
        Set(segments.map(\.id)).count == segments.count && segments.allSatisfy(\.valid)
        && (activeKcal.map { (0...50000).contains($0) } ?? true)
        && (zones.map { z in z.count == 5 && z.allSatisfy { (0...86400).contains($0) } && z.reduce(0,+) <= duration } ?? true)
        && carried.isFinite && carried >= 0 && carried <= 86400
    }

    func elapsed(at now: Date) -> TimeInterval {
        min(86400, carried + (started.map { max(0, now.timeIntervalSince($0)) } ?? 0))
    }
    mutating func pause(at now: Date) {
        carried = elapsed(at: now)
        started = nil
    }
    mutating func resetClock() { started = nil; carried = 0 }
    mutating func log(_ segment: HybridSegment) {
        if let index = segments.firstIndex(where: { $0.id == segment.id }) {
            segments[index] = segment
        } else {
            segments.append(segment)
            resetClock()
            let stations = HybridMove.allCases.filter { !$0.onFoot }
            let count = segments.filter { !$0.move.onFoot }.count
            current = segment.move.onFoot ? stations[count % stations.count] : .run
        }
    }

    static func week(_ history: [Self], containing day: Date, calendar: Calendar = .current) -> [Self] {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: day) else { return [] }
        return history.filter { $0.date >= week.start && $0.date < week.end }
    }
}

/// Device-only. Never included in NutritionStore exports, cloud sync, or Coach context.
@MainActor
final class HybridJournal: ObservableObject {
    struct Archive: Codable, Equatable {
        var draft: HybridPractice?
        var history: [HybridPractice] = []
        var valid: Bool {
            let all = history + [draft].compactMap { $0 }
            return Set(all.map(\.id)).count == all.count && all.allSatisfy(\.valid)
                && history.allSatisfy { !$0.completed.isEmpty && $0.started == nil && $0.carried == 0 }
        }
    }
    @Published private(set) var archive = Archive()
    @Published var message: String?
    private let file: URL
    private var readable = true

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "HybridTraining")) {
        file = directory.appending(path: "practices-v1.json")
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
                guard saved.valid else { throw CocoaError(.fileReadCorruptFile) }
                archive = saved
            }
        } catch {
            readable = false
            message = "Couldn’t open local training history. It has been left untouched. Unlock and reopen the app."
        }
    }

    @discardableResult
    func change(_ update: (inout Archive) -> Void) -> Bool {
        guard readable else { message = "Local history is unavailable. Reopen the app to retry."; return false }
        var next = archive
        update(&next)
        guard next.valid else {
            message = "Check the segment values and make sure zone time fits within completed time."
            return false
        }
        do {
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
            archive = next
            return true
        } catch {
            message = "Couldn’t save this change on your iPhone. Please try again."
            return false
        }
    }

    func practice(_ id: UUID) -> HybridPractice? {
        if let draft = archive.draft, draft.id == id { return draft }
        return archive.history.first { $0.id == id }
    }

    @discardableResult
    func save(_ practice: HybridPractice, finish: Bool = false) -> Bool {
        guard self.practice(practice.id) != nil else { return false }
        return change { next in
            if next.draft?.id == practice.id && !finish { next.draft = practice; return }
            next.history.removeAll { $0.id == practice.id }
            next.history.append(practice)
            next.history.sort { $0.date > $1.date }
            if next.draft?.id == practice.id { next.draft = nil }
        }
    }
}
