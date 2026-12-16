import Foundation

enum TurnDirection: String, Equatable, Sendable {
    case straight = "STRAIGHT"
    case slightLeft = "SLIGHT_LEFT"
    case slightRight = "SLIGHT_RIGHT"
    case left = "LEFT"
    case right = "RIGHT"
    case sharpLeft = "SHARP_LEFT"
    case sharpRight = "SHARP_RIGHT"
    case uTurnLeft = "U_TURN_LEFT"
    case uTurnRight = "U_TURN_RIGHT"

    var isRight: Bool { self == .right || self == .slightRight || self == .sharpRight || self == .uTurnRight }
    var isLeft: Bool { self == .left || self == .slightLeft || self == .sharpLeft || self == .uTurnLeft }
    var isSlight: Bool { self == .slightLeft || self == .slightRight }
    var isSharp: Bool { self == .sharpLeft || self == .sharpRight }
    var isUTurn: Bool { self == .uTurnLeft || self == .uTurnRight }
}

struct PlannedRoundabout: Equatable, Sendable {
    let id: String
    let entryIndex: Int
    let exitIndex: Int
    let entryDistanceMeters: Double
    let exitDistanceMeters: Double
    let exitNumber: Int?
    let exitStreetName: String?
}

struct PlannedTurn: Equatable, Sendable {
    let id: String
    let anchorIndex: Int
    let distanceAlongRouteMeters: Double
    let direction: TurnDirection
    let angleDegrees: Double
    let nextStreetName: String?
    let isExplicitRouterTurn: Bool
}

struct RouteManeuverPlan: Sendable {
    let cumulativeDistances: [Double]
    let totalDistanceMeters: Double
    let roundabouts: [PlannedRoundabout]
    let turns: [PlannedTurn]
}

/// Flagship roundabout & turn maneuver planner matching Android's `RouteManeuverPlanner.kt`:
/// - Recognizes all explicit roundabout tags (`roundabout`, `rotary`, `circular`, `kreisverkehr`)
/// - Includes right-hand-traffic geometric fallback (`R -> CCW arc -> R`)
/// - Enforces strict roundabout turn-suppression zone (`-45m .. +35m`)
/// - Distinguishes real junctions from same-street road curves (`>=62°` same street, `>=32°` street change, `>=48°` unknown)
enum RouteManeuverPlanner {
    static let roundaboutSuppressBeforeM = 45.0
    static let roundaboutSuppressAfterM = 35.0

    static func build(points: [RoutePoint]) -> RouteManeuverPlan {
        guard points.count >= 2 else {
            return RouteManeuverPlan(cumulativeDistances: [0], totalDistanceMeters: 0, roundabouts: [], turns: [])
        }
        var cum = Array(repeating: 0.0, count: points.count)
        for i in 0..<(points.count - 1) {
            cum[i + 1] = cum[i] + GeoMath.haversineMeters(
                lat1: points[i].latitude, lon1: points[i].longitude,
                lat2: points[i + 1].latitude, lon2: points[i + 1].longitude
            )
        }
        let total = cum.last ?? 0

        let explicitRBs = detectExplicitRoundabouts(points: points, cum: cum)
        let geoRBs = detectGeometricRoundabouts(points: points, cum: cum, existing: explicitRBs)
        let allRoundabouts = (explicitRBs + geoRBs).sorted { $0.entryDistanceMeters < $1.entryDistanceMeters }

        let turns = detectTurns(points: points, cum: cum, roundabouts: allRoundabouts)
        return RouteManeuverPlan(
            cumulativeDistances: cum,
            totalDistanceMeters: total,
            roundabouts: allRoundabouts,
            turns: turns
        )
    }

    private static func isExplicitRoundaboutPoint(_ p: RoutePoint) -> Bool {
        let j = (p.junctionType ?? "").lowercased()
        let tm = (p.turnManeuver ?? "").lowercased()
        if j.contains("roundabout") || j.contains("rotary") || j.contains("circular") { return true }
        if tm.contains("roundabout") || tm.contains("rotary") || tm.contains("kreisverkehr") { return true }
        if (p.roundaboutExitNumber ?? 0) > 0 { return true }
        return false
    }

    private static func detectExplicitRoundabouts(points: [RoutePoint], cum: [Double]) -> [PlannedRoundabout] {
        var result: [PlannedRoundabout] = []
        var i = 0
        while i < points.count {
            if isExplicitRoundaboutPoint(points[i]) {
                let start = i
                var exitNum = points[i].roundaboutExitNumber
                var j = i
                while j + 1 < points.count && (isExplicitRoundaboutPoint(points[j + 1]) || (cum[j + 1] - cum[j] < 18 && j + 2 < points.count && isExplicitRoundaboutPoint(points[j + 2]))) {
                    j += 1
                    if exitNum == nil || (exitNum ?? 0) <= 0 {
                        exitNum = points[j].roundaboutExitNumber
                    }
                }
                let end = j
                let computedExit = (exitNum != nil && (exitNum ?? 0) > 0) ? exitNum : estimateExitNumber(points: points, cum: cum, entry: start, exit: end)
                let exitStreet = findStreetAfter(points: points, cum: cum, fromIndex: end)
                result.append(PlannedRoundabout(
                    id: "rb_\(start)",
                    entryIndex: start,
                    exitIndex: end,
                    entryDistanceMeters: cum[start],
                    exitDistanceMeters: cum[end],
                    exitNumber: computedExit,
                    exitStreetName: exitStreet
                ))
                i = end + 1
            } else {
                i += 1
            }
        }
        return result
    }

    /// Detects untagged German right-hand-traffic roundabouts (entry right -> sustained CCW left arc -> exit right).
    private static func detectGeometricRoundabouts(points: [RoutePoint], cum: [Double], existing: [PlannedRoundabout]) -> [PlannedRoundabout] {
        guard points.count >= 12 else { return [] }
        var found: [PlannedRoundabout] = []
        var i = 2
        while i < points.count - 6 {
            let dStart = cum[i]
            if existing.contains(where: { dStart >= $0.entryDistanceMeters - 50 && dStart <= $0.exitDistanceMeters + 50 }) ||
               found.contains(where: { dStart >= $0.entryDistanceMeters - 50 && dStart <= $0.exitDistanceMeters + 50 }) {
                i += 1
                continue
            }
            let entryDelta = localBearingDelta(points: points, cum: cum, index: i, windowM: 14)
            // Entry right deflection (15°..85°)
            if entryDelta >= 15 && entryDelta <= 85 {
                var ccwAccum = 0.0
                var exitIdx = -1
                var k = i + 1
                while k < points.count - 2 && (cum[k] - dStart) <= 165.0 {
                    let segD = localBearingDelta(points: points, cum: cum, index: k, windowM: 10)
                    if segD < -8 { ccwAccum += abs(segD) }
                    if ccwAccum >= 75 && (cum[k] - dStart) >= 22 && segD >= 15 && segD <= 85 {
                        exitIdx = k
                        break
                    }
                    k += 1
                }
                if exitIdx > i + 2 {
                    let arcLen = cum[exitIdx] - dStart
                    let chord = GeoMath.haversineMeters(
                        lat1: points[i].latitude, lon1: points[i].longitude,
                        lat2: points[exitIdx].latitude, lon2: points[exitIdx].longitude
                    )
                    // A genuine roundabout arc bends significantly more than its straight chord
                    if arcLen >= 22 && arcLen <= 165 && chord <= 75 && (arcLen / max(1.0, chord)) >= 1.18 {
                        let exitNum = estimateExitNumber(points: points, cum: cum, entry: i, exit: exitIdx)
                        let exitStreet = findStreetAfter(points: points, cum: cum, fromIndex: exitIdx)
                        found.append(PlannedRoundabout(
                            id: "rb_geo_\(i)",
                            entryIndex: i,
                            exitIndex: exitIdx,
                            entryDistanceMeters: dStart,
                            exitDistanceMeters: cum[exitIdx],
                            exitNumber: exitNum,
                            exitStreetName: exitStreet
                        ))
                        i = exitIdx + 2
                        continue
                    }
                }
            }
            i += 1
        }
        return found
    }

    private static func estimateExitNumber(points: [RoutePoint], cum: [Double], entry: Int, exit: Int) -> Int {
        let beforeIdx = indexAtOffset(cum: cum, from: entry, deltaMeters: -20)
        let afterIdx = indexAtOffset(cum: cum, from: exit, deltaMeters: 20)
        let inBrg = GeoMath.bearingDegrees(
            lat1: points[beforeIdx].latitude, lon1: points[beforeIdx].longitude,
            lat2: points[entry].latitude, lon2: points[entry].longitude
        )
        let outBrg = GeoMath.bearingDegrees(
            lat1: points[exit].latitude, lon1: points[exit].longitude,
            lat2: points[afterIdx].latitude, lon2: points[afterIdx].longitude
        )
        let delta = GeoMath.signedAngleDelta(from: inBrg, to: outBrg)
        if delta >= 45 && delta <= 135 { return 1 }        // Right -> 1st exit
        if abs(delta) < 45 { return 2 }                    // Straight -> 2nd exit
        if delta <= -45 && delta >= -135 { return 3 }      // Left -> 3rd exit
        return 4                                           // U-turn -> 4th exit
    }

    private static func detectTurns(points: [RoutePoint], cum: [Double], roundabouts: [PlannedRoundabout]) -> [PlannedTurn] {
        func insideRoundaboutZone(_ d: Double) -> Bool {
            roundabouts.contains { d >= $0.entryDistanceMeters - roundaboutSuppressBeforeM && d <= $0.exitDistanceMeters + roundaboutSuppressAfterM }
        }

        var rawTurns: [PlannedTurn] = []

        // 1. Explicit router turn tags first
        for i in 1..<(points.count - 1) {
            let d = cum[i]
            if insideRoundaboutZone(d) { continue }
            guard let tm = points[i].turnManeuver?.uppercased(), !tm.isEmpty else { continue }
            if tm.contains("ROUNDABOUT") || tm.contains("ROTARY") { continue }
            if let dir = parseExplicitTurn(tm) {
                if dir == .straight || dir.isSlight { continue }
                let street = points[i].turnStreetName?.trimmedNonEmpty ?? findStreetAfter(points: points, cum: cum, fromIndex: i)
                rawTurns.append(PlannedTurn(
                    id: "turn_\(i)",
                    anchorIndex: i,
                    distanceAlongRouteMeters: d,
                    direction: dir,
                    angleDegrees: abs(localBearingDelta(points: points, cum: cum, index: i, windowM: 18)),
                    nextStreetName: street,
                    isExplicitRouterTurn: true
                ))
            }
        }

        // 2. Geometric fallback for turns missing explicit tags (e.g., recorded routes)
        for i in 2..<(points.count - 2) {
            let d = cum[i]
            if insideRoundaboutZone(d) { continue }
            if rawTurns.contains(where: { abs($0.distanceAlongRouteMeters - d) < 35 }) { continue }

            let shortDelta = localBearingDelta(points: points, cum: cum, index: i, windowM: 16)
            let medDelta = localBearingDelta(points: points, cum: cum, index: i, windowM: 34)
            let absShort = abs(shortDelta)
            let absMed = abs(medDelta)

            // Peak-picking: only emit at local apex
            let prevAbs = abs(localBearingDelta(points: points, cum: cum, index: i - 1, windowM: 16))
            let nextAbs = abs(localBearingDelta(points: points, cum: cum, index: i + 1, windowM: 16))
            if absShort < prevAbs || absShort < nextAbs { continue }

            // Reject gradual road bends (sharpness check)
            let isSharpCorner = absShort >= 0.65 * max(absMed, 1.0)
            let beforeStreet = findStreetBefore(points: points, cum: cum, fromIndex: i)
            let afterStreet = findStreetAfter(points: points, cum: cum, fromIndex: i)
            let streetChanged = beforeStreet != nil && afterStreet != nil &&
                normalizeStreet(beforeStreet!) != normalizeStreet(afterStreet!)
            let sameKnownStreet = beforeStreet != nil && afterStreet != nil &&
                normalizeStreet(beforeStreet!) == normalizeStreet(afterStreet!)

            let threshold: Double
            if sameKnownStreet {
                threshold = 62.0
            } else if streetChanged {
                threshold = 32.0
            } else {
                threshold = 48.0
            }

            if absShort >= threshold && (isSharpCorner || absShort >= 68.0) {
                let dir = classifyAngle(shortDelta)
                if dir == .straight || dir.isSlight { continue }
                rawTurns.append(PlannedTurn(
                    id: "turn_\(i)",
                    anchorIndex: i,
                    distanceAlongRouteMeters: d,
                    direction: dir,
                    angleDegrees: absShort,
                    nextStreetName: streetChanged ? afterStreet : nil,
                    isExplicitRouterTurn: false
                ))
            }
        }

        // 3. Merge consecutive micro-turns within 40m in the same direction
        let sorted = rawTurns.sorted { $0.distanceAlongRouteMeters < $1.distanceAlongRouteMeters }
        var merged: [PlannedTurn] = []
        for turn in sorted {
            if let last = merged.last,
               (turn.distanceAlongRouteMeters - last.distanceAlongRouteMeters) <= 40.0,
               (turn.direction.isRight == last.direction.isRight) {
                if turn.isExplicitRouterTurn && !last.isExplicitRouterTurn {
                    merged[merged.count - 1] = turn
                }
            } else {
                merged.append(turn)
            }
        }
        return merged
    }

    private static func parseExplicitTurn(_ raw: String) -> TurnDirection? {
        if raw.contains("UTURN") || raw.contains("U_TURN") || raw.contains("MAKE_UTURN") {
            return raw.contains("RIGHT") ? .uTurnRight : .uTurnLeft
        }
        if raw.contains("SHARP_LEFT") { return .sharpLeft }
        if raw.contains("SHARP_RIGHT") { return .sharpRight }
        if raw.contains("SLIGHT_LEFT") || raw.contains("KEEP_LEFT") || raw.contains("BEAR_LEFT") { return .slightLeft }
        if raw.contains("SLIGHT_RIGHT") || raw.contains("KEEP_RIGHT") || raw.contains("BEAR_RIGHT") { return .slightRight }
        if raw.contains("LEFT") { return .left }
        if raw.contains("RIGHT") { return .right }
        return nil
    }

    private static func classifyAngle(_ signedDelta: Double) -> TurnDirection {
        let a = abs(signedDelta)
        let right = signedDelta > 0
        if a >= 150 { return right ? .uTurnRight : .uTurnLeft }
        if a >= 115 { return right ? .sharpRight : .sharpLeft }
        if a >= 32 { return right ? .right : .left }
        return .straight
    }

    private static func localBearingDelta(points: [RoutePoint], cum: [Double], index: Int, windowM: Double) -> Double {
        let bIdx = indexAtOffset(cum: cum, from: index, deltaMeters: -windowM)
        let aIdx = indexAtOffset(cum: cum, from: index, deltaMeters: windowM)
        guard bIdx < index, aIdx > index else { return 0 }
        let brgIn = GeoMath.bearingDegrees(
            lat1: points[bIdx].latitude, lon1: points[bIdx].longitude,
            lat2: points[index].latitude, lon2: points[index].longitude
        )
        let brgOut = GeoMath.bearingDegrees(
            lat1: points[index].latitude, lon1: points[index].longitude,
            lat2: points[aIdx].latitude, lon2: points[aIdx].longitude
        )
        return GeoMath.signedAngleDelta(from: brgIn, to: brgOut)
    }

    private static func indexAtOffset(cum: [Double], from idx: Int, deltaMeters: Double) -> Int {
        let target = cum[idx] + deltaMeters
        if deltaMeters < 0 {
            var i = idx
            while i > 0 && cum[i] > target { i -= 1 }
            return i
        } else {
            var i = idx
            while i < cum.count - 1 && cum[i] < target { i += 1 }
            return i
        }
    }

    private static func findStreetBefore(points: [RoutePoint], cum: [Double], fromIndex: Int) -> String? {
        var i = fromIndex - 1
        while i >= 0 && (cum[fromIndex] - cum[i]) <= 45 {
            if let s = points[i].streetName?.trimmedNonEmpty { return s }
            i -= 1
        }
        return nil
    }

    private static func findStreetAfter(points: [RoutePoint], cum: [Double], fromIndex: Int) -> String? {
        var i = fromIndex + 1
        while i < points.count && (cum[i] - cum[fromIndex]) <= 55 {
            if let s = points[i].streetName?.trimmedNonEmpty { return s }
            i += 1
        }
        return nil
    }

    private static func normalizeStreet(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "straße", with: "str")
            .replacingOccurrences(of: "strasse", with: "str")
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
