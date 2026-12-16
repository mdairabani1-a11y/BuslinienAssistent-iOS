import SwiftUI
import MapLibre
import CoreLocation

enum VehicleIconStyle: String {
    case navigationDart
    case modernBus
}

/// Flagship 3D MapLibre Driving Map for iOS:
/// - OpenFreeMap Day/Night vector styles + 3D extruded buildings (`MLNFillExtrusionStyleLayer`)
/// - Multi-layer sapphire/azure blue route ribbon + muted traveled trail
/// - Realistic 3D Ampel (traffic light) icons & German H Haltestelle badges
/// - Zero-skid local-tangent cornering (`[-2.5m .. +4.5m]`) + vsync-locked 3D dart/bus puck
struct MapLibreDrivingView: UIViewRepresentable {
    let route: BusRoute
    let location: CLLocation?
    let matchedDistanceMeters: Double
    let isDark: Bool
    let is3D: Bool
    let vehicleStyle: VehicleIconStyle
    let recenterTrigger: Int
    let overviewTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.clipsToBounds = false

        let styleURL = URL(string: isDark ? Coordinator.darkStyleURL : Coordinator.lightStyleURL)!
        let mapView = MLNMapView(frame: .zero, styleURL: styleURL)
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = context.coordinator
        mapView.logoView.isHidden = true
        mapView.attributionButton.isHidden = true
        mapView.compassView.compassVisibility = .hidden
        mapView.showsUserLocation = false
        container.addSubview(mapView)

        NSLayoutConstraint.activate([
            mapView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            mapView.topAnchor.constraint(equalTo: container.topAnchor),
            mapView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        // Vsync-locked 3D vehicle puck overlay (zero GeoJSON worker lag!)
        let puck = UIImageView(image: Coordinator.makePuckImage(style: vehicleStyle))
        puck.frame = CGRect(x: 0, y: 0, width: 76, height: 76)
        puck.contentMode = .scaleAspectFit
        puck.isUserInteractionEnabled = false
        puck.isHidden = true
        container.addSubview(puck)

        context.coordinator.mapView = mapView
        context.coordinator.puckView = puck
        context.coordinator.prepareRoute(route)

        if let first = route.points.first {
            mapView.setCenter(first.coordinate, zoomLevel: 16.0, animated: false)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let coord = context.coordinator
        coord.parent = self

        if coord.lastIsDark != isDark {
            coord.lastIsDark = isDark
            coord.mapView?.styleURL = URL(string: isDark ? Coordinator.darkStyleURL : Coordinator.lightStyleURL)
        }
        if coord.lastVehicleStyle != vehicleStyle {
            coord.lastVehicleStyle = vehicleStyle
            coord.puckView?.image = Coordinator.makePuckImage(style: vehicleStyle)
        }
        if coord.lastRecenterTrigger != recenterTrigger {
            coord.lastRecenterTrigger = recenterTrigger
            coord.isTracking = true
        }
        if coord.lastOverviewTrigger != overviewTrigger {
            coord.lastOverviewTrigger = overviewTrigger
            coord.showOverview()
        }
        coord.updateNavigation(location: location, matchedDistance: matchedDistanceMeters, is3D: is3D)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        static let lightStyleURL = "https://tiles.openfreemap.org/styles/bright"
        static let darkStyleURL = "https://tiles.openfreemap.org/styles/dark"

        var parent: MapLibreDrivingView
        weak var mapView: MLNMapView?
        weak var puckView: UIImageView?

        var lastIsDark: Bool
        var lastVehicleStyle: VehicleIconStyle
        var lastRecenterTrigger: Int = 0
        var lastOverviewTrigger: Int = 0
        var isTracking: Bool = true

        private var routeCoords: [CLLocationCoordinate2D] = []
        private var routeCumDist: [Double] = []
        private var currentCoord: CLLocationCoordinate2D?
        private var currentBearing: Double = 0

        init(parent: MapLibreDrivingView) {
            self.parent = parent
            self.lastIsDark = parent.isDark
            self.lastVehicleStyle = parent.vehicleStyle
        }

        func prepareRoute(_ route: BusRoute) {
            routeCoords = route.points.map(\.coordinate)
            var cum = Array(repeating: 0.0, count: routeCoords.count)
            for i in 0..<max(0, routeCoords.count - 1) {
                cum[i + 1] = cum[i] + GeoMath.haversineMeters(
                    lat1: routeCoords[i].latitude, lon1: routeCoords[i].longitude,
                    lat2: routeCoords[i + 1].latitude, lon2: routeCoords[i + 1].longitude
                )
            }
            routeCumDist = cum
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            addRouteAndMarkers(to: style)
            add3DBuildings(to: style)
            updatePuckScreenPosition()
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            if reason.contains(.gesturePan) || reason.contains(.gesturePinch) || reason.contains(.gestureRotate) {
                isTracking = false
            }
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) {
            updatePuckScreenPosition()
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            updatePuckScreenPosition()
        }

        func showOverview() {
            guard let mapView, routeCoords.count >= 2 else { return }
            isTracking = false
            var coords = routeCoords
            let polyline = MLNPolyline(coordinates: &coords, count: UInt(coords.count))
            let insets = UIEdgeInsets(top: 130, left: 40, bottom: 130, right: 40)
            mapView.setVisibleCoordinateBounds(polyline.overlayBounds, edgePadding: insets, animated: true, completionHandler: nil)
        }

        func updateNavigation(location: CLLocation?, matchedDistance: Double, is3D: Bool) {
            guard let mapView else { return }
            let targetCoord: CLLocationCoordinate2D
            let targetBearing: Double

            if routeCoords.count >= 2, let (lat, lon, tangentBrg) = localTangentOnRoute(at: matchedDistance) {
                targetCoord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                targetBearing = tangentBrg
            } else if let loc = location {
                targetCoord = loc.coordinate
                targetBearing = loc.course >= 0 ? loc.course : currentBearing
            } else {
                return
            }

            currentCoord = targetCoord
            currentBearing = targetBearing
            updateTraveledLayer(matchedDistance: matchedDistance)

            if isTracking {
                let cam = MLNMapCamera(
                    lookingAtCenter: targetCoord,
                    altitude: is3D ? 280 : 520,
                    pitch: is3D ? 56 : 0,
                    heading: targetBearing
                )
                // Golden sweet-spot inset placing puck comfortably above the slim bottom bar
                let insetTop = mapView.bounds.height * 0.42
                mapView.setCamera(cam, withDuration: 0.22, animationTimingFunction: CAMediaTimingFunction(name: .linear), edgePadding: UIEdgeInsets(top: insetTop, left: 0, bottom: 90, right: 0), completionHandler: nil)
            }
            updatePuckScreenPosition()
        }

        private func updatePuckScreenPosition() {
            guard let mapView, let puckView, let coord = currentCoord else { return }
            let pt = mapView.convert(coord, toPointTo: mapView.superview)
            puckView.isHidden = false
            puckView.center = pt

            let relAngle = CGFloat((currentBearing - mapView.camera.heading) * .pi / 180.0)
            let tiltRad = CGFloat(min(44.0, mapView.camera.pitch * 0.72) * .pi / 180.0)
            var t = CATransform3DIdentity
            t.m34 = -1.0 / 600.0
            t = CATransform3DRotate(t, tiltRad, 1, 0, 0)
            t = CATransform3DRotate(t, relAngle, 0, 0, 1)
            puckView.layer.transform = t
        }

        /// Tight centered local road tangent (`[-2.5m .. +4.5m]`) for zero-skid cornering.
        private func localTangentOnRoute(at dist: Double) -> (Double, Double, Double)? {
            guard let pt = coordAtDistance(dist), let total = routeCumDist.last, total > 1 else { return nil }
            let behind = coordAtDistance(max(0, dist - 2.5)) ?? pt
            let ahead = coordAtDistance(min(total, dist + 4.5)) ?? pt
            let brg = GeoMath.bearingDegrees(lat1: behind.latitude, lon1: behind.longitude, lat2: ahead.latitude, lon2: ahead.longitude)
            return (pt.latitude, pt.longitude, brg)
        }

        private func coordAtDistance(_ dist: Double) -> CLLocationCoordinate2D? {
            guard routeCoords.count >= 2, routeCumDist.count == routeCoords.count else { return nil }
            let total = routeCumDist.last ?? 1
            let d = max(0, min(total, dist))
            var lo = 0, hi = routeCoords.count - 2
            while lo < hi {
                let mid = (lo + hi + 1) >> 1
                if routeCumDist[mid] <= d { lo = mid } else { hi = mid - 1 }
            }
            let segLen = max(0.001, routeCumDist[lo + 1] - routeCumDist[lo])
            let f = max(0, min(1, (d - routeCumDist[lo]) / segLen))
            let a = routeCoords[lo], b = routeCoords[lo + 1]
            return CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * f,
                longitude: a.longitude + (b.longitude - a.longitude) * f
            )
        }

        // MARK: - Style Layers (3D Buildings, Blue Route Ribbon, Traffic Lights, Stops)

        private func add3DBuildings(to style: MLNStyle) {
            guard let vectorSource = style.sources.first(where: { $0 is MLNVectorTileSource }) else { return }
            let layer = MLNFillExtrusionStyleLayer(identifier: "drv-buildings-3d", source: vectorSource)
            layer.sourceLayerIdentifier = "building"
            layer.minimumZoomLevel = 14.5
            layer.fillExtrusionHeight = NSExpression(format: "TERNARY(render_height != nil, render_height, 10)")
            layer.fillExtrusionBase = NSExpression(format: "TERNARY(render_min_height != nil, render_min_height, 0)")
            layer.fillExtrusionHasVerticalGradient = NSExpression(forConstantValue: true)
            layer.fillExtrusionOpacity = NSExpression(forConstantValue: lastIsDark ? 0.72 : 0.78)
            layer.fillExtrusionColor = NSExpression(forConstantValue: lastIsDark
                ? UIColor(red: 0.10, green: 0.15, blue: 0.25, alpha: 1)
                : UIColor(red: 0.90, green: 0.91, blue: 0.94, alpha: 1))
            if let routeHalo = style.layer(withIdentifier: "drv-route-halo") ?? style.layer(withIdentifier: "drv-route-casing") {
                style.insertLayer(layer, below: routeHalo)
            } else {
                style.addLayer(layer)
            }
        }

        private func addRouteAndMarkers(to style: MLNStyle) {
            guard routeCoords.count >= 2 else { return }
            var coords = routeCoords
            let routeLine = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
            let routeSrc = MLNShapeSource(identifier: "drv-route-src", shape: routeLine, options: nil)
            style.addSource(routeSrc)

            // Outer ambient glow halo
            let halo = MLNLineStyleLayer(identifier: "drv-route-halo", source: routeSrc)
            halo.lineJoin = NSExpression(forConstantValue: "round")
            halo.lineCap = NSExpression(forConstantValue: "round")
            halo.lineColor = NSExpression(forConstantValue: lastIsDark
                ? UIColor(red: 0.05, green: 0.65, blue: 0.91, alpha: 0.36)
                : UIColor(red: 0.17, green: 0.50, blue: 1.0, alpha: 0.25))
            halo.lineWidth = NSExpression(forConstantValue: 20)
            halo.lineBlur = NSExpression(forConstantValue: 6)
            style.addLayer(halo)

            let casing = MLNLineStyleLayer(identifier: "drv-route-casing", source: routeSrc)
            casing.lineJoin = NSExpression(forConstantValue: "round")
            casing.lineCap = NSExpression(forConstantValue: "round")
            casing.lineColor = NSExpression(forConstantValue: UIColor(red: 0.05, green: 0.23, blue: 0.55, alpha: 1))
            casing.lineWidth = NSExpression(forConstantValue: 13.5)
            style.addLayer(casing)

            let fill = MLNLineStyleLayer(identifier: "drv-route-line", source: routeSrc)
            fill.lineJoin = NSExpression(forConstantValue: "round")
            fill.lineCap = NSExpression(forConstantValue: "round")
            fill.lineColor = NSExpression(forConstantValue: lastIsDark
                ? UIColor(red: 0.22, green: 0.63, blue: 1.0, alpha: 1)
                : UIColor(red: 0.17, green: 0.50, blue: 1.0, alpha: 1))
            fill.lineWidth = NSExpression(forConstantValue: 9.5)
            style.addLayer(fill)

            // Subtle glossy center highlight
            let core = MLNLineStyleLayer(identifier: "drv-route-core", source: routeSrc)
            core.lineJoin = NSExpression(forConstantValue: "round")
            core.lineCap = NSExpression(forConstantValue: "round")
            core.lineColor = NSExpression(forConstantValue: UIColor(red: 0.88, green: 0.96, blue: 1.0, alpha: 0.42))
            core.lineWidth = NSExpression(forConstantValue: 2.5)
            style.addLayer(core)

            // Directional white chevrons (>>>) spaced every 45m along the route
            if let total = routeCumDist.last, total > 60 {
                var chevFeats: [MLNPointFeature] = []
                var d = 35.0
                while d < total - 25 {
                    if let (lat, lon, brg) = localTangentOnRoute(at: d) {
                        let f = MLNPointFeature()
                        f.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                        f.attributes = ["bearing": brg]
                        chevFeats.append(f)
                    }
                    d += 45.0
                }
                if !chevFeats.isEmpty {
                    style.setImage(Self.makeChevronImage(), forName: "drv-chevron-icon")
                    let chevSrc = MLNShapeSource(identifier: "drv-chevrons-src", features: chevFeats, options: nil)
                    style.addSource(chevSrc)
                    let chevLayer = MLNSymbolStyleLayer(identifier: "drv-chevrons-layer", source: chevSrc)
                    chevLayer.iconImageName = NSExpression(forConstantValue: "drv-chevron-icon")
                    chevLayer.iconRotation = NSExpression(forKeyPath: "bearing")
                    chevLayer.iconRotationAlignment = NSExpression(forConstantValue: "map")
                    chevLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    chevLayer.iconScale = NSExpression(forConstantValue: 0.72)
                    style.addLayer(chevLayer)
                }
            }

            // Traveled muted trail
            let traveledSrc = MLNShapeSource(identifier: "drv-traveled-src", shape: nil, options: nil)
            style.addSource(traveledSrc)
            let traveledLayer = MLNLineStyleLayer(identifier: "drv-route-traveled", source: traveledSrc)
            traveledLayer.lineJoin = NSExpression(forConstantValue: "round")
            traveledLayer.lineCap = NSExpression(forConstantValue: "round")
            traveledLayer.lineColor = NSExpression(forConstantValue: lastIsDark
                ? UIColor(red: 0.30, green: 0.37, blue: 0.48, alpha: 0.9)
                : UIColor(red: 0.58, green: 0.66, blue: 0.78, alpha: 0.95))
            traveledLayer.lineWidth = NSExpression(forConstantValue: 9.5)
            style.addLayer(traveledLayer)

            // Haltestellen (German H badges + names)
            let stopFeats: [MLNPointFeature] = parent.route.points.filter(\.isBusStop).map { p in
                let f = MLNPointFeature()
                f.coordinate = p.coordinate
                f.attributes = ["name": p.busStopName ?? "Haltestelle"]
                return f
            }
            if !stopFeats.isEmpty {
                style.setImage(Self.makeHaltestelleImage(), forName: "drv-stop-h")
                let stopSrc = MLNShapeSource(identifier: "drv-stops-src", features: stopFeats, options: nil)
                style.addSource(stopSrc)
                let stopLayer = MLNSymbolStyleLayer(identifier: "drv-stops-layer", source: stopSrc)
                stopLayer.iconImageName = NSExpression(forConstantValue: "drv-stop-h")
                stopLayer.iconScale = NSExpression(forConstantValue: 0.85)
                stopLayer.text = NSExpression(forKeyPath: "name")
                stopLayer.textFontSize = NSExpression(forConstantValue: 12)
                stopLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.5)))
                stopLayer.textColor = NSExpression(forConstantValue: lastIsDark ? UIColor.white : UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1))
                stopLayer.textHaloColor = NSExpression(forConstantValue: lastIsDark ? UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.95) : UIColor.white)
                stopLayer.textHaloWidth = NSExpression(forConstantValue: 1.8)
                style.addLayer(stopLayer)
            }

            // Realistic 3D Ampel (Traffic lights)
            if let signals = parent.route.trafficSignals, !signals.isEmpty {
                let sigFeats: [MLNPointFeature] = signals.compactMap { pair in
                    guard pair.count >= 2 else { return nil }
                    let f = MLNPointFeature()
                    f.coordinate = CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
                    return f
                }
                if !sigFeats.isEmpty {
                    style.setImage(Self.makeTrafficLightImage(), forName: "drv-ampel-icon")
                    let sigSrc = MLNShapeSource(identifier: "drv-traffic-src", features: sigFeats, options: nil)
                    style.addSource(sigSrc)
                    let sigLayer = MLNSymbolStyleLayer(identifier: "drv-traffic-layer", source: sigSrc)
                    sigLayer.iconImageName = NSExpression(forConstantValue: "drv-ampel-icon")
                    sigLayer.iconScale = NSExpression(forConstantValue: 0.78)
                    sigLayer.iconAnchor = NSExpression(forConstantValue: "bottom")
                    sigLayer.iconAllowsOverlap = NSExpression(forConstantValue: false)
                    style.addLayer(sigLayer)
                }
            }
        }

        private func updateTraveledLayer(matchedDistance: Double) {
            guard let style = mapView?.style,
                  let src = style.source(withIdentifier: "drv-traveled-src") as? MLNShapeSource,
                  routeCoords.count >= 2, matchedDistance > 5 else { return }
            var sub: [CLLocationCoordinate2D] = []
            for i in routeCoords.indices {
                if routeCumDist[i] <= matchedDistance {
                    sub.append(routeCoords[i])
                } else { break }
            }
            if let cur = currentCoord { sub.append(cur) }
            guard sub.count >= 2 else { return }
            src.shape = MLNPolylineFeature(coordinates: &sub, count: UInt(sub.count))
        }

        // MARK: - High-DPI Bitmap Renderers (Sculpted 3D Dart, 3D Bus, Realistic Ampel, German H)

        static func makePuckImage(style: VehicleIconStyle) -> UIImage {
            let size = CGSize(width: 96, height: 96)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                let cx = size.width / 2
                let cy = size.height / 2

                if style == .navigationDart {
                    // Ground drop shadow
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: 6), blur: 10, color: UIColor.black.withAlphaComponent(0.38).cgColor)
                    let arrow = UIBezierPath()
                    arrow.move(to: CGPoint(x: cx, y: 14))
                    arrow.addLine(to: CGPoint(x: 78, y: 78))
                    arrow.addLine(to: CGPoint(x: cx, y: 63))
                    arrow.addLine(to: CGPoint(x: 18, y: 78))
                    arrow.close()
                    UIColor.white.setFill()
                    arrow.fill()
                    cg.restoreGState()

                    // Sculpted 3D Left Facet (Bright Azure)
                    let leftF = UIBezierPath()
                    leftF.move(to: CGPoint(x: cx, y: 18))
                    leftF.addLine(to: CGPoint(x: cx, y: 60))
                    leftF.addLine(to: CGPoint(x: 23, y: 73))
                    leftF.close()
                    UIColor(red: 0.22, green: 0.65, blue: 1.0, alpha: 1).setFill()
                    leftF.fill()

                    // Sculpted 3D Right Facet (Deep Cobalt)
                    let rightF = UIBezierPath()
                    rightF.move(to: CGPoint(x: cx, y: 18))
                    rightF.addLine(to: CGPoint(x: 73, y: 73))
                    rightF.addLine(to: CGPoint(x: cx, y: 60))
                    rightF.close()
                    UIColor(red: 0.08, green: 0.36, blue: 0.88, alpha: 1).setFill()
                    rightF.fill()
                } else {
                    // Sleek 3D German City Bus
                    let bodyRect = CGRect(x: cx - 18, y: 14, width: 36, height: 68)
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: 5), blur: 8, color: UIColor.black.withAlphaComponent(0.38).cgColor)
                    let body = UIBezierPath(roundedRect: bodyRect, cornerRadius: 9)
                    UIColor.white.setFill()
                    body.fill()
                    cg.restoreGState()

                    // Blue transit roof stripe
                    let stripe = UIBezierPath(roundedRect: bodyRect.insetBy(dx: 3, dy: 3), cornerRadius: 7)
                    UIColor(red: 0.10, green: 0.40, blue: 0.91, alpha: 1).setFill()
                    stripe.fill()

                    // Panoramic windshield
                    let glass = UIBezierPath(roundedRect: CGRect(x: cx - 13, y: 18, width: 26, height: 13), cornerRadius: 4)
                    UIColor(red: 0.08, green: 0.14, blue: 0.24, alpha: 1).setFill()
                    glass.fill()

                    // Roof AC unit
                    let ac = UIBezierPath(roundedRect: CGRect(x: cx - 9, y: 40, width: 18, height: 20), cornerRadius: 4)
                    UIColor.white.withAlphaComponent(0.92).setFill()
                    ac.fill()

                    // Headlights & Taillights
                    UIColor(red: 1.0, green: 0.95, blue: 0.65, alpha: 1).setFill()
                    UIBezierPath(ovalIn: CGRect(x: cx - 13, y: 13, width: 5, height: 3)).fill()
                    UIBezierPath(ovalIn: CGRect(x: cx + 8, y: 13, width: 5, height: 3)).fill()
                    UIColor(red: 0.95, green: 0.22, blue: 0.22, alpha: 1).setFill()
                    UIBezierPath(ovalIn: CGRect(x: cx - 13, y: 79, width: 6, height: 3)).fill()
                    UIBezierPath(ovalIn: CGRect(x: cx + 7, y: 79, width: 6, height: 3)).fill()
                }
            }
        }

        static func makeTrafficLightImage() -> UIImage {
            let size = CGSize(width: 34, height: 54)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                // Mounting stem
                UIColor(red: 0.14, green: 0.18, blue: 0.25, alpha: 1).setFill()
                UIBezierPath(roundedRect: CGRect(x: 15, y: 40, width: 4, height: 11), cornerRadius: 2).fill()

                // White legibility halo + dark gunmetal housing
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                let housing = UIBezierPath(roundedRect: CGRect(x: 7, y: 4, width: 20, height: 38), cornerRadius: 8)
                UIColor(red: 0.12, green: 0.15, blue: 0.22, alpha: 1).setFill()
                housing.fill()
                UIColor.white.withAlphaComponent(0.85).setStroke()
                housing.lineWidth = 1.6
                housing.stroke()
                cg.restoreGState()

                // 3 LED glass lenses (Red, Amber, Green)
                let colors: [UIColor] = [
                    UIColor(red: 1.00, green: 0.23, blue: 0.19, alpha: 1),
                    UIColor(red: 1.00, green: 0.80, blue: 0.00, alpha: 1),
                    UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)
                ]
                for (idx, color) in colors.enumerated() {
                    let rect = CGRect(x: 12.5, y: 8.5 + CGFloat(idx) * 10.5, width: 9, height: 9)
                    color.setFill()
                    UIBezierPath(ovalIn: rect).fill()
                    UIColor.white.withAlphaComponent(0.55).setFill()
                    UIBezierPath(ovalIn: CGRect(x: rect.minX + 1.8, y: rect.minY + 1.5, width: 2.6, height: 2.6)).fill()
                }
            }
        }

        static func makeChevronImage() -> UIImage {
            let size = CGSize(width: 18, height: 18)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 4, y: 12))
                p.addLine(to: CGPoint(x: 9, y: 5))
                p.addLine(to: CGPoint(x: 14, y: 12))
                p.lineWidth = 2.6
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                UIColor.white.withAlphaComponent(0.92).setStroke()
                p.stroke()
            }
        }

        static func makeHaltestelleImage() -> UIImage {
            let size = CGSize(width: 28, height: 28)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                UIColor(red: 1.0, green: 0.83, blue: 0.0, alpha: 1).setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor(red: 0.0, green: 0.48, blue: 0.30, alpha: 1).setStroke()
                let ring = UIBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
                ring.lineWidth = 3
                ring.stroke()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 13, weight: .black),
                    .foregroundColor: UIColor(red: 0.0, green: 0.48, blue: 0.30, alpha: 1)
                ]
                let str = "H" as NSString
                let sz = str.size(withAttributes: attrs)
                str.draw(at: CGPoint(x: (size.width - sz.width) / 2, y: (size.height - sz.height) / 2), withAttributes: attrs)
            }
        }
    }
}
