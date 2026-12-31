import Foundation
import Security

struct NAGISENWidgetSnapshot: Codable {
    static let groupID = "QUC3ZC876T.com.nagisen.app.shared"
    static let storageKey = "nagisen.widget.snapshot.v1"

    var date: Date
    var calories: Int
    var calorieGoal: Int
    var protein: Int
    var carbs: Int
    var fat: Int
    var water: Int
    var waterGoal: Int
    var steps: Int?
    var moveCalories: Int?
    var moveGoalCalories: Int?
    var distanceKilometers: Double?
    var weekCalories: [Int?]

    static var empty: Self {
        .init(date: .now, calories: 0, calorieGoal: 2000, protein: 0,
              carbs: 0, fat: 0, water: 0, waterGoal: 2500,
              steps: nil, moveCalories: nil, moveGoalCalories: nil, distanceKilometers: nil,
              weekCalories: Array(repeating: nil, count: 7))
    }

    static func load() -> Self? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: storageKey,
            kSecAttrAccount as String: "current",
            kSecAttrAccessGroup as String: groupID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              Calendar.current.isDateInToday(snapshot.date) else { return nil }
        return snapshot
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.storageKey,
            kSecAttrAccount as String: "current",
            kSecAttrAccessGroup as String: Self.groupID
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }
}
