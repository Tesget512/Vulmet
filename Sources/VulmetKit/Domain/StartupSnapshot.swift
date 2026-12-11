import Foundation

public struct StartupSnapshotEnvelope<Payload: Codable>: Codable {
    public static var currentSchemaVersion: Int { 1 }

    public let schemaVersion: Int
    public let savedAt: Date
    public let payload: Payload

    public init(schemaVersion: Int = StartupSnapshotEnvelope.currentSchemaVersion, savedAt: Date = Date(), payload: Payload) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.payload = payload
    }
}

public enum StartupSnapshotStore {
    public static func load<Payload: Codable>(
        _ type: Payload.Type,
        from url: URL,
        maxAge: TimeInterval = 7 * 24 * 3600
    ) -> Payload? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? decoder.decode(StartupSnapshotEnvelope<Payload>.self, from: data) else {
            return nil
        }
        guard envelope.schemaVersion == StartupSnapshotEnvelope<Payload>.currentSchemaVersion else {
            return nil
        }
        if maxAge > 0, abs(Date().timeIntervalSince(envelope.savedAt)) > maxAge {
            return nil
        }
        return envelope.payload
    }

    @discardableResult
    public static func save<Payload: Codable>(_ payload: Payload, to url: URL) -> Bool {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(StartupSnapshotEnvelope(payload: payload))
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
