import CryptoKit
import Foundation

/// Last known entity states per server, so dashboards can show tiles before Home Assistant answers.
enum StateCache {
    private static var directory: URL {
        URL.cachesDirectory.appending(path: "States", directoryHint: .isDirectory)
    }

    private static func file(for server: URL) -> URL {
        let digest = SHA256.hash(data: Data(server.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(name).json", directoryHint: .notDirectory)
    }

    struct Snapshot: Sendable {
        var states: [Entity.ID: Entity] = [:]
        var conditions: [JSONValue: Bool] = [:]
    }

    private struct Stored: Codable {
        struct Condition: Codable {
            let condition: JSONValue
            let result: Bool
        }
        let states: [Entity]
        let conditions: [Condition]
    }

    static func load(for server: URL) -> Snapshot {
        guard let data = try? Data(contentsOf: file(for: server)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return Snapshot() }
        return Snapshot(
            states: Dictionary(stored.states.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest }),
            conditions: Dictionary(stored.conditions.map { ($0.condition, $0.result) }, uniquingKeysWith: { _, latest in latest })
        )
    }

    static func save(_ snapshot: Snapshot, for server: URL) {
        let stored = Stored(states: Array(snapshot.states.values),
                            conditions: snapshot.conditions.map { .init(condition: $0.key, result: $0.value) })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: server), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
