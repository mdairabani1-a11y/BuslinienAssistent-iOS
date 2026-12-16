import Foundation
import CoreLocation

enum VoiceStage: Hashable, Sendable {
    case preview
    case execute
}

struct NavigationSnapshot: Sendable {
    let matchedDistanceMeters: Double
    let remainingDistanceMeters: Double
    let progressFraction: Double
    let speedKmh: Int
    let speedLimitKmh: Int?
    let currentStreetName: String?
    let isOffRoute: Bool
    let distanceFromRouteMeters: Double
    let nextRoundabout: (roundabout: PlannedRoundabout, distanceMeters: Double)?
    let nextTurn: (turn: PlannedTurn, distanceMeters: Double)?
    let nextNextText: String?
    let nextStopName: String?
    let nextStopDistanceMeters: Double?
    let nextStopOrdinal: Int
    let totalStops: Int
    let etaMinutes: Int
    let arrivalClock: String
    let voicePrompt: String?
}

/// Calm, flagship German voice state machine (max 2 stages: PREVIEW 150..260m + EXECUTE <=75m,
/// strict anti-repeat hysteresis, 4s cooldown, silent on STRAIGHT/SLIGHT).
final class VoiceGuidanceStateMachine {
    private var spokenStages: [String: Set<VoiceStage>] = [:]
    private var lastSpokenTime: TimeInterval = 0
    private let cooldownSeconds: TimeInterval = 4.0

    func reset() {
        spokenStages.removeAll()
        lastSpokenTime = 0
    }

    func evaluate(
        roundabout: (PlannedRoundabout, Double)?,
        turn: (PlannedTurn, Double)?,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> String? {
        let useRoundabout = NavigationEngine.isRoundaboutPriority(roundabout: roundabout, turn: turn)
        if useRoundabout, let (rb, dist) = roundabout {
            return trigger(id: rb.id, distance: dist, now: now) { stage in
                Self.roundaboutPhrase(exit: rb.exitNumber, street: rb.exitStreetName, stage: stage)
            }
        }
        if let (t, dist) = turn {
            if t.direction == .straight || t.direction.isSlight { return nil }
            return trigger(id: t.id, distance: dist, now: now) { stage in
                Self.turnPhrase(direction: t.direction, street: t.nextStreetName, stage: stage)
            }
        }
        return nil
    }

    private func trigger(id: String, distance: Double, now: TimeInterval, phrase: (VoiceStage) -> String) -> String? {
        guard distance >= -5 else { return nil }
        var stages = spokenStages[id] ?? []

        // Stage 2: EXECUTE (<= 75m)
        if distance <= 75.0 {
            guard !stages.contains(.execute) else { return nil }
            stages.insert(.preview) // Never fire preview after execute
            stages.insert(.execute)
            spokenStages[id] = stages
            lastSpokenTime = now
            return phrase(.execute)
        }

        // Stage 1: PREVIEW (150m..260m)
        if distance >= 150.0 && distance <= 260.0 {
            guard !stages.contains(.preview), (now - lastSpokenTime) >= cooldownSeconds else { return nil }
            stages.insert(.preview)
            spokenStages[id] = stages
            lastSpokenTime = now
            return phrase(.preview)
        }

        return nil
    }

    static func germanOrdinal(_ n: Int) -> String {
        switch n {
        case 1: return "erste"
        case 2: return "zweite"
        case 3: return "dritte"
        case 4: return "vierte"
        case 5: return "fünfte"
        case 6: return "sechste"
        default: return "\(n)."
        }
    }

    static func roundaboutPhrase(exit: Int?, street: String?, stage: VoiceStage) -> String {
        let prefix = stage == .preview ? "In 200 Metern im Kreisverkehr " : "Im Kreisverkehr "
        let core: String
        if let e = exit, e > 0 {
            core = "die \(germanOrdinal(e)) Ausfahrt nehmen"
        } else {
            core = "den Kreisverkehr verlassen"
        }
        if stage == .preview, let s = street, !s.isEmpty {
            return "\(prefix)\(core) auf die \(s)."
        }
        return "\(prefix)\(core)."
    }

    static func turnPhrase(direction: TurnDirection, street: String?, stage: VoiceStage) -> String {
        let action: String
        switch direction {
        case .left: action = "links abbiegen"
        case .right: action = "rechts abbiegen"
        case .sharpLeft: action = "scharf links abbiegen"
        case .sharpRight: action = "scharf rechts abbiegen"
        case .uTurnLeft, .uTurnRight: action = "wenden"
        default: action = "geradeaus weiterfahren"
        }
        if stage == .preview {
            if let s = street, !s.isEmpty {
                return "In 200 Metern \(action) in die \(s)."
            }
            return "In 200 Metern \(action)."
        } else {
            return "Jetzt \(action)."
        }
    }
}

/// Core navigation state engine for iOS matching Android's `NavigationEngine.kt`.
final class NavigationEngine {
    private var route: BusRoute
    private(set) var plan: RouteManeuverPlan
    private var stops: [(index: Int, distance: Double, name: String)] = []
    private var lastMatchedDistance: Double = 0
    private let voiceMachine = VoiceGuidanceStateMachine()

    init(route: BusRoute) {
        self.route = route
        self.plan = RouteManeuverPlanner.build(points: route.points)
        self.stops = route.points.enumerated().compactMap { idx, p in
            guard p.isBusStop else { return nil }
            let d = idx < plan.cumulativeDistances.count ? plan.cumulativeDistances[idx] : 0
            return (idx, d, p.busStopName ?? "Haltestelle")
        }
    }

    func reset() {
        lastMatchedDistance = 0
        voiceMachine.reset()
    }

    static func isRoundaboutPriority(roundabout: (PlannedRoundabout, Double)?, turn: (PlannedTurn, Double)?) -> Bool {
        guard let (_, rbDist) = roundabout else { return false }
        if rbDist <= 15 { return true } // Inside or entering roundabout
        guard let (_, tDist) = turn else { return true }
        return rbDist <= tDist + 50.0
    }

    func update(location: CLLocation, simulatedDistance: Double? = nil) -> NavigationSnapshot {
        let pts = route.points
        let cum = plan.cumulativeDistances
        guard pts.count >= 2 else {
            return NavigationSnapshot(
                matchedDistanceMeters: 0, remainingDistanceMeters: 0, progressFraction: 0,
                speedKmh: 0, speedLimitKmh: nil, currentStreetName: nil, isOffRoute: false,
                distanceFromRouteMeters: 0, nextRoundabout: nil, nextTurn: nil, nextNextText: nil,
                nextStopName: nil, nextStopDistanceMeters: nil, nextStopOrdinal: 0, totalStops: 0,
                etaMinutes: 0, arrivalClock: "--:--", voicePrompt: nil
            )
        }

        // Match along route (forward-biased window to handle overlapping out-and-back bus loops!)
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        let matchedDist: Double

        if let simD = simulatedDistance {
            matchedDist = max(0, min(plan.totalDistanceMeters, simD))
            bestIdx = indexForDistance(matchedDist)
            bestDist = 0
        } else {
            for i in pts.indices {
                let dAlong = cum[i]
                // Prefer nearby forward window within [-80m .. +600m] when already matched
                if lastMatchedDistance > 0 && (dAlong < lastMatchedDistance - 80 || dAlong > lastMatchedDistance + 600) {
                    continue
                }
                let d = GeoMath.haversineMeters(
                    lat1: location.coordinate.latitude, lon1: location.coordinate.longitude,
                    lat2: pts[i].latitude, lon2: pts[i].longitude
                )
                if d < bestDist { bestDist = d; bestIdx = i }
            }
            if bestDist > 120 {
                // Global fallback search
                for i in pts.indices {
                    let d = GeoMath.haversineMeters(
                        lat1: location.coordinate.latitude, lon1: location.coordinate.longitude,
                        lat2: pts[i].latitude, lon2: pts[i].longitude
                    )
                    if d < bestDist { bestDist = d; bestIdx = i }
                }
            }
            matchedDist = cum[bestIdx]
        }

        let isOffRoute = bestDist > 65.0
        if !isOffRoute {
            lastMatchedDistance = max(lastMatchedDistance, matchedDist)
        }

        let remaining = max(0, plan.totalDistanceMeters - matchedDist)
        let progress = plan.totalDistanceMeters > 0 ? min(1.0, max(0.0, matchedDist / plan.totalDistanceMeters)) : 0

        let nextRB: (PlannedRoundabout, Double)? = plan.roundabouts
            .first { $0.exitDistanceMeters >= matchedDist - 10 }
            .map { ($0, max(0, $0.entryDistanceMeters - matchedDist)) }

        let nextTurn: (PlannedTurn, Double)? = plan.turns
            .first { $0.distanceAlongRouteMeters >= matchedDist - 8 }
            .map { ($0, max(0, $0.distanceAlongRouteMeters - matchedDist)) }

        // Next-next ("Danach") preview
        let primaryDist = Self.isRoundaboutPriority(roundabout: nextRB, turn: nextTurn)
            ? (nextRB?.0.exitDistanceMeters ?? matchedDist)
            : (nextTurn?.0.distanceAlongRouteMeters ?? matchedDist)

        var nextNext: String? = nil
        if let followRB = plan.roundabouts.first(where: { $0.entryDistanceMeters > primaryDist + 20 }) {
            let ex = followRB.exitNumber.map { "\($0). Ausfahrt" } ?? "Ausfahrt"
            nextNext = "Kreisverkehr · \(ex)"
        } else if let followT = plan.turns.first(where: { $0.distanceAlongRouteMeters > primaryDist + 20 }) {
            nextNext = followT.direction.isRight ? "Rechts abbiegen" : "Links abbiegen"
        }

        // Next Haltestelle
        var nextStopOrd = max(0, stops.count - 1)
        var nextStopName: String? = stops.last?.name
        var nextStopDist: Double? = nil
        for (ord, st) in stops.enumerated() {
            if st.distance >= matchedDist - 15 {
                nextStopOrd = ord
                nextStopName = st.name
                nextStopDist = max(0, st.distance - matchedDist)
                break
            }
        }

        let speedMps = max(0, location.speed)
        let speedKmh = Int((speedMps * 3.6).rounded())
        let avgSpeedMps = max(speedMps, 7.2) // ~26 km/h urban bus fallback
        let etaSec = remaining / avgSpeedMps
        let etaMin = max(1, Int((etaSec / 60.0).rounded()))
        let arrivalDate = Date().addingTimeInterval(etaSec)
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        df.locale = Locale(identifier: "de_DE")
        let arrivalStr = df.string(from: arrivalDate)

        let prompt = isOffRoute ? nil : voiceMachine.evaluate(roundabout: nextRB, turn: nextTurn)

        return NavigationSnapshot(
            matchedDistanceMeters: matchedDist,
            remainingDistanceMeters: remaining,
            progressFraction: progress,
            speedKmh: speedKmh,
            speedLimitKmh: pts[bestIdx].maxSpeedKmh,
            currentStreetName: pts[bestIdx].streetName,
            isOffRoute: isOffRoute,
            distanceFromRouteMeters: bestDist,
            nextRoundabout: nextRB,
            nextTurn: nextTurn,
            nextNextText: nextNext,
            nextStopName: nextStopName,
            nextStopDistanceMeters: nextStopDist,
            nextStopOrdinal: nextStopOrd,
            totalStops: stops.count,
            etaMinutes: etaMin,
            arrivalClock: arrivalStr,
            voicePrompt: prompt
        )
    }

    private func indexForDistance(_ target: Double) -> Int {
        let cum = plan.cumulativeDistances
        var lo = 0, hi = cum.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if cum[mid] <= target { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
