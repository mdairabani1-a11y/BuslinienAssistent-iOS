import Foundation
import CoreLocation

struct RoutePoint: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double
    var timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var speed: Float = 0
    var isBusStop: Bool = false
    var busStopName: String? = nil
    var junctionType: String? = nil
    var streetName: String? = nil
    var maxSpeedKmh: Int? = nil
    var roundaboutExitNumber: Int? = nil
    var turnManeuver: String? = nil
    var turnStreetName: String? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(
        latitude: Double,
        longitude: Double,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        speed: Float = 0,
        isBusStop: Bool = false,
        busStopName: String? = nil,
        junctionType: String? = nil,
        streetName: String? = nil,
        maxSpeedKmh: Int? = nil,
        roundaboutExitNumber: Int? = nil,
        turnManeuver: String? = nil,
        turnStreetName: String? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.speed = speed
        self.isBusStop = isBusStop
        self.busStopName = busStopName
        self.junctionType = junctionType
        self.streetName = streetName
        self.maxSpeedKmh = maxSpeedKmh
        self.roundaboutExitNumber = roundaboutExitNumber
        self.turnManeuver = turnManeuver
        self.turnStreetName = turnStreetName
    }

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, timestamp, speed, isBusStop, busStopName
        case junctionType, streetName, maxSpeedKmh, roundaboutExitNumber
        case turnManeuver, turnStreetName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        speed = try c.decodeIfPresent(Float.self, forKey: .speed) ?? 0
        isBusStop = try c.decodeIfPresent(Bool.self, forKey: .isBusStop) ?? false
        busStopName = try c.decodeIfPresent(String.self, forKey: .busStopName)
        junctionType = try c.decodeIfPresent(String.self, forKey: .junctionType)
        streetName = try c.decodeIfPresent(String.self, forKey: .streetName)
        maxSpeedKmh = try c.decodeIfPresent(Int.self, forKey: .maxSpeedKmh)
        roundaboutExitNumber = try c.decodeIfPresent(Int.self, forKey: .roundaboutExitNumber)
        turnManeuver = try c.decodeIfPresent(String.self, forKey: .turnManeuver)
        turnStreetName = try c.decodeIfPresent(String.self, forKey: .turnStreetName)
    }
}

struct BusRoute: Codable, Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var description: String = ""
    var createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var points: [RoutePoint] = []
    var roundaboutEnrichedAt: Int64 = 0
    var trafficSignals: [[Double]]? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, description, createdAt, points, roundaboutEnrichedAt, trafficSignals
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        description: String = "",
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        points: [RoutePoint] = [],
        roundaboutEnrichedAt: Int64 = 0,
        trafficSignals: [[Double]]? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.createdAt = createdAt
        self.points = points
        self.roundaboutEnrichedAt = roundaboutEnrichedAt
        self.trafficSignals = trafficSignals
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Unbenannte Linie"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? Int64(Date().timeIntervalSince1970 * 1000)
        points = try c.decodeIfPresent([RoutePoint].self, forKey: .points) ?? []
        roundaboutEnrichedAt = try c.decodeIfPresent(Int64.self, forKey: .roundaboutEnrichedAt) ?? 0
        trafficSignals = try c.decodeIfPresent([[Double]].self, forKey: .trafficSignals)
    }

    var isImported: Bool {
        let d = description.lowercased()
        return d.contains("import") || d.contains("openstreetmap") || d.contains("gtfs") || d.contains("tomtom")
    }

    var stopCount: Int {
        points.filter(\.isBusStop).count
    }

    var lineBadge: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "Linie ", options: .caseInsensitive) {
            let after = trimmed[range.upperBound...].split(separator: ":").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if !after.isEmpty && after.count <= 6 { return after }
        }
        return trimmed.split(whereSeparator: { $0 == " " || $0 == ":" }).first.map { String($0.prefix(5)) } ?? "BUS"
    }

    var routeBodyName: String {
        if let idx = name.firstIndex(of: ":") {
            let after = name[name.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            if !after.isEmpty { return after }
        }
        return name
    }

    func calculateTotalDistanceMeters() -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0..<(points.count - 1) {
            total += GeoMath.haversineMeters(
                lat1: points[i].latitude, lon1: points[i].longitude,
                lat2: points[i + 1].latitude, lon2: points[i + 1].longitude
            )
        }
        return total
    }

    var estimatedDurationMinutes: Int {
        let km = calculateTotalDistanceMeters() / 1000.0
        return max(1, Int((km / 24.0 * 60.0).rounded()))
    }
}

struct DienstplanRunSummary: Codable, Hashable, Sendable {
    var completedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var routeCount: Int = 0
    var distanceMeters: Float = 0
    var estimatedDurationMs: Int64 = 0
}

struct Dienstplan: Codable, Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var routeIds: [String] = []
    var recurringDays: Set<Int> = [] // 1=Mo .. 7=So
    var startTimes: [String] = []    // HH:mm
    var completedRuns: [DienstplanRunSummary] = []
    var createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
}

struct UserProfile: Codable, Hashable, Sendable {
    var uid: String = ""
    var displayName: String = ""
    var email: String = ""
    var photoUrl: String? = nil
    var planStatus: String = "trial"
    var admin: Bool = false
    var createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)

    static let privilegedAdminEmails: Set<String> = [
        "humamjd.xp@gmail.com",
        "dairabani@gmail.com"
    ]

    var isAdmin: Bool {
        admin || Self.privilegedAdminEmails.contains(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

struct ProblemReport: Codable, Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var userId: String = ""
    var userEmail: String = ""
    var routeId: String = ""
    var routeName: String = ""
    var type: String = ""
    var description: String = ""
    var latitude: Double? = nil
    var longitude: Double? = nil
    var nearestIndex: Int? = nil
    var guidancePhase: String = ""
    var status: String = "offen" // "offen", "in Arbeit", "erledigt"
    var adminReply: String = ""
    var createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
}

struct CloudSyncResult: Sendable {
    var downloadedRoutes: Int = 0
    var uploadedRoutes: Int = 0
    var downloadedPlans: Int = 0
    var uploadedPlans: Int = 0
    var error: String? = nil
}

enum GeoMath {
    static func haversineMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6_371_000.0
        let phi1 = lat1 * .pi / 180.0
        let phi2 = lat2 * .pi / 180.0
        let dPhi = (lat2 - lat1) * .pi / 180.0
        let dLambda = (lon2 - lon1) * .pi / 180.0
        let a = sin(dPhi / 2.0) * sin(dPhi / 2.0) +
                cos(phi1) * cos(phi2) * sin(dLambda / 2.0) * sin(dLambda / 2.0)
        return r * 2.0 * asin(min(1.0, sqrt(max(0.0, a))))
    }

    static func bearingDegrees(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let phi1 = lat1 * .pi / 180.0
        let phi2 = lat2 * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let y = sin(dLon) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLon)
        return (atan2(y, x) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    static func signedAngleDelta(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360.0)
        if d > 180.0 { d -= 360.0 }
        if d < -180.0 { d += 360.0 }
        return d
    }

    static func formatDistanceDE(_ meters: Double) -> String {
        let m = max(0, meters)
        if m < 1000 {
            let rounded = Int((m / 10.0).rounded()) * 10
            return rounded <= 15 ? "Jetzt" : "\(rounded) m"
        }
        let km = m / 1000.0
        return String(format: "%.1f km", locale: Locale(identifier: "de_DE"), km)
    }
}
