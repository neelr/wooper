import Foundation

// Mirrors the JSON from the `home` smart-home API (served on the tailnet at
// https://home.tail90f369.ts.net, backed by Home Assistant on the Raspberry Pi).

struct HomeState: Codable {
    let lights: [Light]
    let sensors: Sensors
    let vacuum: VacuumInfo
    let buttons: [DoorbellButton]?   // doorbell mice battery (newer servers only)
}

/// A doorbell mouse's last known battery (read over Bluetooth every 10 min).
struct DoorbellButton: Codable, Identifiable {
    let door: String
    let pct: Int?
    let t: Double?
    let connected: Bool
    var id: String { door }
    var low: Bool { (pct ?? 100) < 15 }
}

struct Light: Codable, Identifiable {
    let id: String
    let name: String
    var on: Bool
    var brightness: Int   // 0–100
    var kelvin: Int
    var minK: Int
    var maxK: Int

    enum CodingKeys: String, CodingKey {
        case id, name, on, brightness, kelvin
        case minK = "min_k"
        case maxK = "max_k"
    }
}

struct SensorValue: Codable {
    let state: String?
    let unit: String?
}

struct Sensors: Codable {
    let temp: SensorValue
    let humidity: SensorValue
    let battery: SensorValue
    let download: SensorValue
    let upload: SensorValue
    let sunrise: SensorValue
    let sunset: SensorValue
}

struct VacuumInfo: Codable {
    let state: String?
    let name: String?
}

/// One doorbell log entry: rings at a door within 3 minutes, condensed by the
/// server (`GET /api/doorbell`, newest first). Times are unix seconds.
struct DoorbellChunk: Codable, Identifiable {
    let door: String
    let first: Double
    let last: Double
    let count: Int
    var id: String { "\(door)-\(first)" }
    var firstDate: Date { Date(timeIntervalSince1970: first) }
    var lastDate: Date { Date(timeIntervalSince1970: last) }
}
