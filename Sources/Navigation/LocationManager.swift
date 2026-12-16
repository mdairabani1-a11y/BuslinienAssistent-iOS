import Foundation
import CoreLocation
import Combine

/// Unified real GPS (CoreLocation) + Route Simulation provider (`1x / 2x / 4x`) for iOS.
final class DrivingLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var currentLocation: CLLocation?
    @Published var isSimulating: Bool = false
    @Published var simSpeedMultiplier: Double = 1.0
    @Published var simulatedDistanceMeters: Double? = nil

    private let manager = CLLocationManager()
    private var simTimer: Timer?
    private var simPoints: [RoutePoint] = []
    private var simCumDist: [Double] = []
    private var simAlongMeters: Double = 0
    private var simLastTick: TimeInterval = 0
    var onSimulationFinished: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = 2
        manager.allowsBackgroundLocationUpdates = false
    }

    func startGPS() {
        stopSimulation()
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func stopAll() {
        stopSimulation()
        manager.stopUpdatingLocation()
    }

    func startSimulation(route: BusRoute) {
        guard route.points.count >= 2 else { return }
        manager.stopUpdatingLocation()
        simTimer?.invalidate()

        simPoints = route.points
        var cum = Array(repeating: 0.0, count: simPoints.count)
        for i in 0..<(simPoints.count - 1) {
            cum[i + 1] = cum[i] + GeoMath.haversineMeters(
                lat1: simPoints[i].latitude, lon1: simPoints[i].longitude,
                lat2: simPoints[i + 1].latitude, lon2: simPoints[i + 1].longitude
            )
        }
        simCumDist = cum
        simAlongMeters = 0
        simLastTick = ProcessInfo.processInfo.systemUptime
        isSimulating = true
        simulatedDistanceMeters = 0

        simTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.tickSimulation()
        }
    }

    func stopSimulation() {
        simTimer?.invalidate()
        simTimer = nil
        isSimulating = false
        simulatedDistanceMeters = nil
    }

    func cycleSimSpeed() {
        switch simSpeedMultiplier {
        case ..<1.5: simSpeedMultiplier = 2.0
        case ..<3.0: simSpeedMultiplier = 4.0
        default: simSpeedMultiplier = 1.0
        }
    }

    private func tickSimulation() {
        guard isSimulating, let total = simCumDist.last, total > 1 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.5, max(0.02, now - simLastTick))
        simLastTick = now

        let baseSpeedMps = 11.5 // ~41 km/h bus simulation speed
        simAlongMeters += baseSpeedMps * simSpeedMultiplier * dt
        if simAlongMeters >= total {
            simAlongMeters = total
            emitSimulatedPosition(at: total, speed: 0)
            stopSimulation()
            onSimulationFinished?()
            return
        }
        emitSimulatedPosition(at: simAlongMeters, speed: baseSpeedMps * simSpeedMultiplier)
    }

    private func emitSimulatedPosition(at dist: Double, speed: Double) {
        guard let (lat, lon, brg) = interpolateAlongRoute(distance: dist) else { return }
        simulatedDistanceMeters = dist
        let loc = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            course: brg,
            speed: speed,
            timestamp: Date()
        )
        currentLocation = loc
    }

    private func interpolateAlongRoute(distance: Double) -> (Double, Double, Double)? {
        guard simPoints.count >= 2, simCumDist.count == simPoints.count else { return nil }
        let total = simCumDist.last ?? 1
        let d = max(0, min(total, distance))
        var lo = 0, hi = simPoints.count - 2
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if simCumDist[mid] <= d { lo = mid } else { hi = mid - 1 }
        }
        let segLen = max(0.001, simCumDist[lo + 1] - simCumDist[lo])
        let frac = max(0, min(1, (d - simCumDist[lo]) / segLen))
        let a = simPoints[lo], b = simPoints[lo + 1]
        let lat = a.latitude + (b.latitude - a.latitude) * frac
        let lon = a.longitude + (b.longitude - a.longitude) * frac
        let brg = GeoMath.bearingDegrees(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
        return (lat, lon, brg)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !isSimulating, let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 80 else { return }
        currentLocation = loc
    }
}
