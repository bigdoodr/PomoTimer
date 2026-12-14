import Foundation

/// A break that is running (or was running) while the app may not have been
/// on screen: started from a notification reply, which can't show a Live
/// Activity itself, or in the app before it was closed. Persisted in
/// UserDefaults so reopening the app can show the time remaining.
struct PendingBreak: Codable, Equatable {
    var endEpoch: TimeInterval
    var minutes: Int
    var sessionNumber: Int

    private static let defaultsKey = "pendingBreak"

    static func load() -> PendingBreak? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(PendingBreak.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
