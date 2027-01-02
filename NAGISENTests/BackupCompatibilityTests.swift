import SQLite3
import XCTest
@testable import NAGISEN

final class BackupCompatibilityTests: XCTestCase {
    private var store: NutritionStore!

    private static func minimalBackup(extra: String = "") -> Data {
        let json = """
        {
          "entries": [],
          "customFoods": [],
          "goals": {"calories": 2000, "protein": 120, "carbs": 250, "fat": 65}
          \(extra.isEmpty ? "" : "," + extra)
        }
        """
        return Data(json.utf8)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = NutritionStore()
        XCTAssertTrue(store.restoreJSON(Self.minimalBackup()), "baseline restore must succeed")
    }

    private func legacy(count: Int = 1563, end: String = "2026-10-29") -> LegacyStreak {
        LegacyStreak(source: "Lose It!", count: count, lastConfirmedDayKey: end,
                     timeZoneIdentifier: "Africa/Casablanca")
    }

    private func exportedObject() throws -> [String: Any] {
        let data = try XCTUnwrap(store.exportJSON())
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Export shape

    func testExportCarriesLegacyStreakAndSchemaVersion() throws {
        XCTAssertTrue(store.applyLegacyStreak(legacy()))
        let object = try exportedObject()
        let legacyObject = try XCTUnwrap(object["legacyStreak"] as? [String: Any])
        XCTAssertEqual(legacyObject["count"] as? Int, 1563)
        XCTAssertEqual(legacyObject["lastConfirmedDayKey"] as? String, "2026-10-29")
        XCTAssertEqual(legacyObject["source"] as? String, "Lose It!")
        XCTAssertEqual(legacyObject["verification"] as? String, "user-confirmed")
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
    }

    func testRepeatedApplicationDoesNotLowerTheAchievement() {
        XCTAssertTrue(store.applyLegacyStreak(legacy(count: 1563)))
        XCTAssertTrue(store.applyLegacyStreak(legacy(count: 3)))
        XCTAssertEqual(store.legacyStreak?.count, 1563)
    }

    func testLongestRecordedTracksTheAchievement() {
        XCTAssertTrue(store.applyLegacyStreak(legacy()))
        XCTAssertEqual(store.longestStreakRecorded, 1563)
        XCTAssertEqual(store.streakSnapshot(asOf: .now).longestStreak, 1563)
    }

    // MARK: - Fallback copy

    /// Spelled out on purpose: a collection left out of a save still compiles.
    private static let collections: Set<String> = [
        "entries", "customFoods", "goals", "profile", "dietPreferences", "weights", "waterEntries",
        "waterGoalML", "caffeineEntries", "caffeineHalfLifeHours", "caffeineBedtimeHour", "foodPrices",
        "costFoods", "appearance", "creatineTakenDays", "supplements", "supplementDays", "activities",
        "savedRoutes", "segments", "activityGoals", "completedLoggingDays", "workouts", "strengthRecords",
        "workoutSplit", "challengePlans", "questSeenIDs", "trophyNames", "goalAdjustments", "weekdayGoals",
        "foodsToAvoid", "savedRecipes", "groceryStock", "groceryPlan", "legacyStreak",
        "longestStreakRecorded", "loseItImports"
    ]

    /// When the database refuses a write, the whole diary goes to UserDefaults, and a launch that
    /// finds no finished database starts from that copy.
    func testFallbackCopyHoldsEveryCollectionAndTheNextLaunchReadsIt() throws {
        let defaults = UserDefaults.standard
        let key = "nagisen.nutrition.v1"
        let previous = defaults.data(forKey: key)
        let support = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask).first)
        var other: OpaquePointer?
        defer {
            sqlite3_exec(other, "ROLLBACK", nil, nil, nil)
            sqlite3_close(other)
            defaults.set(previous, forKey: key)
        }
        XCTAssertEqual(sqlite3_open(support.appendingPathComponent("NAGISEN/nutrition.sqlite").path, &other), SQLITE_OK)

        let noon = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertTrue(store.applyLegacyStreak(legacy()))
        store.workoutSplit = WorkoutSplitTemplate.boxingStrength.split
        store.groceryPlan = GroceryPlan(createdAt: noon, days: [], stockSnapshot: [])
        store.waterEntries = [WaterEntry(date: noon, milliliters: 250)]
        defaults.removeObject(forKey: key)

        XCTAssertEqual(sqlite3_exec(other, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        store.waterGoalML = 3100
        XCTAssertEqual(sqlite3_exec(other, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        let data = try XCTUnwrap(defaults.data(forKey: key), "a refused write must be kept")
        let kept = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let exported = try exportedObject()
        XCTAssertEqual(Set(kept.keys), Self.collections)
        XCTAssertEqual(Set(exported.keys), Self.collections.union(["schemaVersion"]))

        func waterDate(_ object: [String: Any]) -> Any? {
            (object["waterEntries"] as? [[String: Any]])?.first?["date"]
        }
        XCTAssertEqual(waterDate(kept) as? Double, noon.timeIntervalSinceReferenceDate)
        XCTAssertEqual(waterDate(exported) as? String, "2026-09-21T14:13:20Z")

        XCTAssertEqual(sqlite3_exec(other, "DELETE FROM records WHERE key = 'schemaReady'", nil, nil, nil), SQLITE_OK)
        let relaunched = NutritionStore()
        XCTAssertEqual(relaunched.waterGoalML, 3100, "only the fallback copy holds this value")
        XCTAssertEqual(relaunched.waterEntries.first?.milliliters, 250)
        XCTAssertEqual(relaunched.workoutSplit, WorkoutSplitTemplate.boxingStrength.split)
        XCTAssertEqual(relaunched.groceryPlan?.createdAt, noon)
        XCTAssertEqual(relaunched.legacyStreak?.count, 1563)
    }

    // MARK: - Apple Health import

    func testHealthSamplesImportOnceWithoutDuplicatesOrBadValues() {
        let noon = Date(timeIntervalSince1970: 1_790_000_000)
        let nextDay = noon.addingTimeInterval(86_400)
        let run = HealthWorkout(id: UUID(), name: "Running", date: noon, minutes: 30, calories: 300)
        let scale = HealthWeightSample(id: UUID(), date: noon, kilograms: 90, source: "Scale")
        XCTAssertTrue(store.importHealth(workouts: [run], weights: [scale]) == (1, 1))
        XCTAssertTrue(store.importHealth(workouts: [run], weights: [scale]) == (0, 0), "the same samples again")

        let sameRun = HealthWorkout(id: UUID(), name: "Running", date: noon.addingTimeInterval(4 * 60), minutes: 32, calories: nil)
        let sameWeight = HealthWeightSample(id: UUID(), date: noon.addingTimeInterval(59 * 60), kilograms: 90.04, source: "Watch")
        XCTAssertTrue(store.importHealth(workouts: [sameRun], weights: [sameWeight]) == (0, 0), "another device's copy")

        let empty = HealthWorkout(id: UUID(), name: "Running", date: nextDay, minutes: 0, calories: nil)
        let impossible = HealthWeightSample(id: UUID(), date: nextDay, kilograms: 501, source: "Scale")
        XCTAssertTrue(store.importHealth(workouts: [empty], weights: [impossible]) == (0, 0), "unusable values")

        XCTAssertEqual(store.workouts.map(\.healthSampleID), [run.id])
        XCTAssertEqual(store.weights.map(\.healthSampleID), [scale.id])
    }

    // MARK: - Restore compatibility

    func testBackupWithoutLegacyFieldsStillRestores() throws {
        // This is exactly what NAGISEN wrote before this change.
        XCTAssertTrue(store.restoreJSON(Self.minimalBackup()))
        XCTAssertNil(store.legacyStreak)
        XCTAssertNoThrow(try exportedObject())
    }

    func testStreakSurvivesExportAndRestore() throws {
        XCTAssertTrue(store.applyLegacyStreak(legacy()))
        let exported = try XCTUnwrap(store.exportJSON())

        // Wipe it, then restore the file.
        XCTAssertTrue(store.restoreJSON(Self.minimalBackup()))
        XCTAssertNil(store.legacyStreak)

        XCTAssertTrue(store.restoreJSON(exported))
        XCTAssertEqual(store.legacyStreak?.count, 1563)
        XCTAssertEqual(store.legacyStreak?.lastConfirmedDayKey, "2026-10-29")
        XCTAssertEqual(store.longestStreakRecorded, 1563)
    }

    func testWorkoutSplitSurvivesExportAndRestore() throws {
        store.workoutSplit = WorkoutSplitTemplate.boxingStrength.split
        let exported = try XCTUnwrap(store.exportJSON())
        XCTAssertTrue(store.restoreJSON(Self.minimalBackup()))
        XCTAssertNil(store.workoutSplit)
        XCTAssertTrue(store.restoreJSON(exported))
        XCTAssertEqual(store.workoutSplit, WorkoutSplitTemplate.boxingStrength.split)
    }

    func testSupplementsSurviveExportAndRestore() throws {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        store.supplements = [Supplement.creatineID, "vitaminD", "custom:Beetroot"]
        store.setSupplementTaken(Supplement.creatineID, true, on: day)
        store.setSupplementTaken("vitaminD", true, on: day)
        let data = try XCTUnwrap(store.exportJSON())
        let restored = NutritionStore()
        XCTAssertTrue(restored.restoreJSON(data))
        XCTAssertEqual(restored.supplements, [Supplement.creatineID, "vitaminD", "custom:Beetroot"])
        XCTAssertTrue(restored.supplementTaken(Supplement.creatineID, on: day))
        XCTAssertTrue(restored.creatineTaken(on: day), "creatine stays in its original field for older builds")
        XCTAssertTrue(restored.supplementTaken("vitaminD", on: day))
        XCTAssertFalse(restored.supplementTaken("custom:Beetroot", on: day))
        XCTAssertEqual(Supplement.find("custom:Beetroot")?.name, "Beetroot")
    }

    func testEditingALoggedFoodKeepsItsPlaceAndTime() {
        let food = Food(name: "Oats", brand: "", serving: "40 g", calories: 150, protein: 5, carbs: 27, fat: 3)
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        store.add(food, to: .breakfast, servings: 1, on: day, quantity: 1, unit: "serving")
        var entry = store.entries.last!
        entry.servings = 2
        entry.meal = .snacks
        store.update(entry)
        XCTAssertEqual(store.entries.filter { $0.id == entry.id }.count, 1)
        XCTAssertEqual(store.entries.last?.calories, 300)
        XCTAssertEqual(store.entries.last?.meal, .snacks)
        XCTAssertEqual(store.entries.last?.date, day)
    }

    func testRecordedActivitiesSurviveExportAndRestore() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let activity = RecordedActivity(kind: .run, start: start, points: [
            .init(latitude: 33.5, longitude: -7.6, altitude: 12, date: start, segment: 0),
            .init(latitude: 33.505, longitude: -7.6, altitude: 15, date: start.addingTimeInterval(180), segment: 0),
        ])
        store.saveActivity(activity)
        XCTAssertEqual(store.workouts.first?.activity, "Run", "the activity also counts as a workout")
        let restored = NutritionStore()
        XCTAssertTrue(restored.restoreJSON(try XCTUnwrap(store.exportJSON())))
        XCTAssertEqual(restored.activities.count, 1)
        XCTAssertEqual(restored.activities.first?.points.count, 2)
        XCTAssertEqual(restored.activities.first?.workoutID, restored.workouts.first?.id)
        restored.deleteActivity(try XCTUnwrap(restored.activities.first))
        XCTAssertTrue(restored.activities.isEmpty)
        XCTAssertFalse(restored.workouts.contains { $0.activity == "Run" })
    }

    func testOlderBackupWithCreatineHistoryStartsWithCreatineChosen() {
        XCTAssertTrue(store.restoreJSON(Self.minimalBackup(extra: #""creatineTakenDays": ["2026-10-01"]"#)))
        XCTAssertEqual(store.supplements, [Supplement.creatineID])
    }

    func testMalformedWorkoutSplitIsNotRestored() {
        let broken = Self.minimalBackup(extra: """
        "workoutSplit": {"name": "Custom", "days": ["Push"]}
        """)
        XCTAssertFalse(store.restoreJSON(broken))
    }

    func testGroceryPlanRebalancesAfterEatingAndReturnsFoodAfterDeletion() throws {
        let date = Calendar.current.startOfDay(for: .now)
        let rice = Food(name: "Rice", serving: "100 g", calories: 100,
                        protein: 0, carbs: 25, fat: 0)
        let stock = [GroceryStock(food: rice, servings: 10)]
        let target = NutritionGoals(calories: 500, protein: 0, carbs: 125, fat: 0)
        let initial = try XCTUnwrap(GroceryPlanner.make(stock: stock, count: 1, start: date,
            goalsForDate: { _ in target }, avoiding: [], diary: []))
        XCTAssertEqual(initial.days[0].calories, 500)

        let eaten = DiaryEntry(food: rice, meal: .lunch, servings: 2, date: date)
        let replanned = try XCTUnwrap(GroceryPlanner.make(stock: stock, count: 1, start: date,
            goalsForDate: { _ in target }, avoiding: [], diary: [eaten],
            anchorEntryIDs: initial.anchorEntryIDs))
        XCTAssertEqual(replanned.days[0].calories, 300)
        XCTAssertEqual(replanned.stockSnapshot[0].servings, 8)

        let afterDelete = try XCTUnwrap(GroceryPlanner.make(stock: stock, count: 1, start: date,
            goalsForDate: { _ in target }, avoiding: [], diary: [],
            anchorEntryIDs: initial.anchorEntryIDs))
        XCTAssertEqual(afterDelete.days[0].calories, 500)
        XCTAssertEqual(afterDelete.stockSnapshot[0].servings, 10)
    }

    func testUnknownFutureFieldsArePreserved() throws {
        let future = Self.minimalBackup(extra: """
        "futureField": {"nested": [1, 2, 3]}, "schemaVersion": 9
        """)
        XCTAssertTrue(store.restoreJSON(future))
        let object = try exportedObject()
        XCTAssertEqual(object["schemaVersion"] as? Int, 9, "a newer schema marker must not be downgraded")
        let futureField = try XCTUnwrap(object["futureField"] as? [String: Any])
        XCTAssertEqual(futureField["nested"] as? [Int], [1, 2, 3])
    }

    func testMalformedLegacyStreakRejectsTheWholeFile() {
        let broken = Self.minimalBackup(extra: """
        "legacyStreak": {"source": "Lose It!", "count": 0, "lastConfirmedDayKey": "2026-10-29"}
        """)
        XCTAssertFalse(store.restoreJSON(broken))
        XCTAssertNil(store.legacyStreak)
    }

    func testCorruptFileIsRejected() {
        XCTAssertFalse(store.restoreJSON(Data("{ not json".utf8)))
    }

    func testImplausibleGoalsAreRejected() {
        let bad = Data("""
        {"entries": [], "customFoods": [], "goals": {"calories": 10, "protein": 120, "carbs": 250, "fat": 65}}
        """.utf8)
        XCTAssertFalse(store.restoreJSON(bad))
    }

    // MARK: - Import commit

    func testImportKeepsExistingRecordsAndIsIdempotent() throws {
        store.add(Food(name: "Existing breakfast", serving: "1 bowl", calories: 300,
                       protein: 10, carbs: 40, fat: 8), to: .breakfast, servings: 1, on: .now)
        let before = store.entries.count
        XCTAssertEqual(before, 1)

        let csv = """
        Date,Meal,Food,Calories,Protein,Carbs,Fat
        2026-10-28,Dinner,Tagine,540,32,40,22
        2026-10-29,Lunch,Couscous,610,24,82,18
        """
        let plan = LoseItImporter.preview(files: [LoseItSourceFile(name: "food.csv", data: Data(csv.utf8))],
                                          existingEntryFingerprints: store.entryFingerprints,
                                          existingWeights: store.weights)

        let outcome = store.importLoseIt(plan)
        XCTAssertEqual(outcome, .imported(entries: 2, weights: 0, legacyApplied: false))
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertTrue(store.entries.contains { $0.food.name == "Existing breakfast" })
        XCTAssertEqual(store.loseItImports.count, 1)

        // Re-import exactly the same data.
        let again = LoseItImporter.preview(files: [LoseItSourceFile(name: "food.csv", data: Data(csv.utf8))],
                                           existingEntryFingerprints: store.entryFingerprints,
                                           existingWeights: store.weights)
        XCTAssertEqual(store.importLoseIt(again), .nothingNew)
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(store.loseItImports.count, 1)
    }

    func testImportAppliesTheLegacyStreakAlongsideHistory() throws {
        let json = """
        {
          "legacyStreak": {"source": "Lose It!", "count": 1563, "lastConfirmedDate": "2026-10-29",
                           "timeZone": "Africa/Casablanca", "verification": "user-confirmed"},
          "entries": [{"date": "2026-10-28", "meal": "Dinner", "food": "Tagine", "calories": 540}]
        }
        """
        let plan = LoseItImporter.preview(files: [LoseItSourceFile(name: "migration.json", data: Data(json.utf8))],
                                          existingEntryFingerprints: store.entryFingerprints,
                                          existingWeights: store.weights)
        let outcome = store.importLoseIt(plan)
        XCTAssertEqual(outcome, .imported(entries: 1, weights: 0, legacyApplied: true))
        XCTAssertEqual(store.legacyStreak?.count, 1563)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.loseItImports.first?.legacyCount, 1563)
    }

    func testImportDoesNotTouchGoalsOrProfile() {
        store.goals.calories = 1850
        store.profile = PersonalProfile(age: 33, heightCm: 180, targetWeightKg: 78)
        let csv = "Date,Food,Calories\n2026-10-29,Toast,120\n"
        let plan = LoseItImporter.preview(files: [LoseItSourceFile(name: "food.csv", data: Data(csv.utf8))],
                                          existingEntryFingerprints: store.entryFingerprints,
                                          existingWeights: store.weights)
        _ = store.importLoseIt(plan)
        XCTAssertEqual(store.goals.calories, 1850)
        XCTAssertEqual(store.profile.age, 33)
        XCTAssertEqual(store.profile.targetWeightKg, 78)
    }

    // MARK: - Restart persistence

    func testStreakSurvivesANewStoreInstance() {
        XCTAssertTrue(store.applyLegacyStreak(legacy()))
        let reopened = NutritionStore()
        XCTAssertEqual(reopened.legacyStreak?.count, 1563)
        XCTAssertEqual(reopened.legacyStreak?.lastConfirmedDayKey, "2026-10-29")
        XCTAssertEqual(reopened.longestStreakRecorded, 1563)
    }

    // MARK: - Finishing the day earns the next one

    private func todayKey() -> String {
        StreakEngine.dayKey(for: Date(), calendar: .current)
    }

    private func yesterdayKey() -> String {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        return StreakEngine.dayKey(for: yesterday, calendar: .current)
    }

    func testVersionOneRecordMovesItsAnchorBackADay() {
        let record = LegacyStreak(source: "Lose It!", count: 1563,
                                  lastConfirmedDayKey: "2026-10-29",
                                  timeZoneIdentifier: "Africa/Casablanca",
                                  migrationVersion: 1)
        let migrated = record.migratedToCurrentVersion
        XCTAssertEqual(migrated.lastConfirmedDayKey, "2026-10-28")
        XCTAssertEqual(migrated.count, 1563, "the achievement keeps every day it had")
        XCTAssertEqual(migrated.migrationVersion, 3)
        XCTAssertEqual(migrated.migratedToCurrentVersion, migrated, "migration is idempotent")
    }

    func testFinishingTheConfirmationDayAddsTheNextDay() {
        // A v1 record confirmed today: before finishing anything, the streak is 1,563.
        let record = LegacyStreak(source: "Lose It!", count: 1563,
                                  lastConfirmedDayKey: todayKey(),
                                  timeZoneIdentifier: "Africa/Casablanca",
                                  migrationVersion: 1)
        XCTAssertTrue(store.applyLegacyStreak(record))
        XCTAssertEqual(store.legacyStreak?.lastConfirmedDayKey, yesterdayKey())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1563)

        // Pressing Done Logging is what earns the next day.
        store.setLoggingComplete(true, on: Date())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1564)
    }

    func testUndoingTheDayTakesTheDayBackAway() {
        let record = LegacyStreak(source: "Lose It!", count: 1563,
                                  lastConfirmedDayKey: todayKey(),
                                  timeZoneIdentifier: "Africa/Casablanca",
                                  migrationVersion: 1)
        XCTAssertTrue(store.applyLegacyStreak(record))
        store.setLoggingComplete(true, on: Date())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1564)
        store.setLoggingComplete(false, on: Date())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1563)
    }

    func testMigrationHandsTheConfirmationDayBackToTheUser() {
        // v1 counted the confirmation day inside the achievement, so its flag did nothing.
        store.setLoggingComplete(true, on: Date())
        XCTAssertTrue(store.isLoggingComplete(on: Date()))

        let record = LegacyStreak(source: "Lose It!", count: 1563,
                                  lastConfirmedDayKey: todayKey(),
                                  timeZoneIdentifier: "Africa/Casablanca",
                                  migrationVersion: 1)
        XCTAssertTrue(store.applyLegacyStreak(record))
        XCTAssertEqual(store.legacyStreak?.lastConfirmedDayKey, yesterdayKey())
        // The day is offered again, so pressing Done Logging can earn it.
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1563)

        store.setLoggingComplete(true, on: Date())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1564)
    }

    func testUntickingAMiddleDayEndsTheRunAtTheGap() {
        let yesterday = yesterdayKey()
        XCTAssertTrue(store.applyLegacyStreak(
            LegacyStreak(source: "Lose It!", count: 1563, lastConfirmedDayKey: yesterday,
                         timeZoneIdentifier: "Africa/Casablanca")))
        store.setLoggingComplete(true, on: Date())
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1564)

        // Two days back inside the run, and the run stops right after the hole.
        let twoBack = Calendar.current.date(byAdding: .day, value: -2, to: Date())!
        store.setLoggingComplete(false, on: twoBack)
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 2,
                       "yesterday and today survive; the rest ends at the gap")

        store.setLoggingComplete(true, on: twoBack)
        XCTAssertEqual(store.streakSnapshot(asOf: Date()).activeStreak, 1564)
    }

    func testMigratedRecordSurvivesAReinstallRestore() {
        let record = LegacyStreak(source: "Lose It!", count: 1563,
                                  lastConfirmedDayKey: "2026-10-29",
                                  timeZoneIdentifier: "Africa/Casablanca",
                                  migrationVersion: 1)
        XCTAssertTrue(store.applyLegacyStreak(record))
        let exported = try! XCTUnwrap(store.exportJSON())
        let reopened = NutritionStore()
        XCTAssertTrue(reopened.restoreJSON(exported))
        XCTAssertEqual(reopened.legacyStreak?.lastConfirmedDayKey, "2026-10-28")
        XCTAssertEqual(reopened.legacyStreak?.migrationVersion, 3)
        XCTAssertEqual(reopened.legacyStreak?.count, 1563)
        XCTAssertEqual(reopened.completedLoggingDays.count, 1563,
                       "every achievement day survives the restore as a real mark")
    }
}
