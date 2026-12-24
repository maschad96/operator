import Foundation

public struct WidgetSnapshot: Codable, Sendable {
    public let online: Bool
    public let activeRuns: Int
    public let ramPercent: Int
    public let projectsCount: Int
    public let modelLabel: String
    public let updatedAt: Date

    private static let key = "operator.widget_snapshot_v1"

    public static func save(_ snapshot: WidgetSnapshot) {
        let defaults = UserDefaults(suiteName: OperatorConfig.appGroupID) ?? .standard
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: key)
        }
    }

    public static func load() -> WidgetSnapshot? {
        let defaults = UserDefaults(suiteName: OperatorConfig.appGroupID) ?? .standard
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}
