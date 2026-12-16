import SwiftUI
import MapLibre
import CoreLocation

/// Dedicated full-screen live MapLibre map for Bus Route Recording (always visible immediately, matching Android RecorderScreen).
struct MapLibreRecorderView: UIViewRepresentable {
    let recordedPoints: [RoutePoint]
    let currentLocation: CLLocation?
    let isDark: Bool
    let recenterTrigger: Int

    func makeCoordinator() -> Coordinator { Coordinator(isDark: isDark) }

    func makeUIView(context: Context) -> MLNMapView {
        let styleURL = URL(string: isDark ? MapLibreDrivingView.Coordinator.darkStyleURL : MapLibreDrivingView.Coordinator.lightStyleURL)!
        let mapView = MLNMapView(frame: .zero, styleURL: styleURL)
        mapView.delegate = context.coordinator
        mapView.logoView.isHidden = true
        mapView.attributionButton.isHidden = true
        mapView.showsUserLocation = true
        mapView.userTrackingMode = .follow
        // Default center in Germany until first GPS fix arrives
        let initial = currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: 52.375, longitude: 8.630)
        mapView.setCenter(initial, zoomLevel: 15.5, animated: false)
        context.coordinator.mapView = mapView
        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        let c = context.coordinator
        if c.isDark != isDark {
            c.isDark = isDark
            mapView.styleURL = URL(string: isDark ? MapLibreDrivingView.Coordinator.darkStyleURL : MapLibreDrivingView.Coordinator.lightStyleURL)
        }
        if c.lastRecenter != recenterTrigger {
            c.lastRecenter = recenterTrigger
            if let loc = currentLocation {
                mapView.setCenter(loc.coordinate, zoomLevel: max(15.5, mapView.zoomLevel), animated: true)
            }
        }
        if !c.hasCenteredOnGPS, let loc = currentLocation {
            c.hasCenteredOnGPS = true
            mapView.setCenter(loc.coordinate, zoomLevel: 16.0, animated: true)
        }
        c.updateOverlay(points: recordedPoints)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        weak var mapView: MLNMapView?
        var isDark: Bool
        var lastRecenter = 0
        var hasCenteredOnGPS = false
        private var pendingPoints: [RoutePoint] = []

        init(isDark: Bool) { self.isDark = isDark }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            let lineSrc = MLNShapeSource(identifier: "rec-line-src", shape: nil, options: nil)
            style.addSource(lineSrc)

            let glow = MLNLineStyleLayer(identifier: "rec-line-glow", source: lineSrc)
            glow.lineJoin = NSExpression(forConstantValue: "round")
            glow.lineCap = NSExpression(forConstantValue: "round")
            glow.lineColor = NSExpression(forConstantValue: UIColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 0.30))
            glow.lineWidth = NSExpression(forConstantValue: 16)
            style.addLayer(glow)

            let core = MLNLineStyleLayer(identifier: "rec-line-core", source: lineSrc)
            core.lineJoin = NSExpression(forConstantValue: "round")
            core.lineCap = NSExpression(forConstantValue: "round")
            core.lineColor = NSExpression(forConstantValue: UIColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0))
            core.lineWidth = NSExpression(forConstantValue: 7)
            style.addLayer(core)

            style.setImage(MapLibreDrivingView.Coordinator.makeHaltestelleImage(), forName: "rec-stop-h")
            let stopSrc = MLNShapeSource(identifier: "rec-stops-src", shape: nil, options: nil)
            style.addSource(stopSrc)
            let stopLayer = MLNSymbolStyleLayer(identifier: "rec-stops-layer", source: stopSrc)
            stopLayer.iconImageName = NSExpression(forConstantValue: "rec-stop-h")
            stopLayer.iconScale = NSExpression(forConstantValue: 0.9)
            stopLayer.text = NSExpression(forKeyPath: "name")
            stopLayer.textFontSize = NSExpression(forConstantValue: 12)
            stopLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.5)))
            stopLayer.textColor = NSExpression(forConstantValue: isDark ? UIColor.white : UIColor.black)
            stopLayer.textHaloColor = NSExpression(forConstantValue: isDark ? UIColor.black : UIColor.white)
            stopLayer.textHaloWidth = NSExpression(forConstantValue: 1.6)
            style.addLayer(stopLayer)

            updateOverlay(points: pendingPoints)
        }

        func updateOverlay(points: [RoutePoint]) {
            pendingPoints = points
            guard let style = mapView?.style else { return }
            if let lineSrc = style.source(withIdentifier: "rec-line-src") as? MLNShapeSource {
                if points.count >= 2 {
                    var coords = points.map(\.coordinate)
                    lineSrc.shape = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
                } else {
                    lineSrc.shape = nil
                }
            }
            if let stopSrc = style.source(withIdentifier: "rec-stops-src") as? MLNShapeSource {
                let feats: [MLNPointFeature] = points.filter(\.isBusStop).map { p in
                    let f = MLNPointFeature()
                    f.coordinate = p.coordinate
                    f.attributes = ["name": p.busStopName ?? "Haltestelle"]
                    return f
                }
                stopSrc.shape = MLNShapeCollectionFeature(shapes: feats)
            }
        }
    }
}

struct RecorderView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @StateObject private var gps = DrivingLocationProvider()
    @State private var isRecording = false
    @State private var isPaused = false
    @State private var isDarkMap = true
    @State private var recenterTrigger = 0
    @State private var recordedPoints: [RoutePoint] = []
    @State private var elapsedSeconds: Int = 0
    @State private var timer: Timer? = nil

    @State private var showStopNameDialog = false
    @State private var pendingStopName = ""
    @State private var showSaveDialog = false
    @State private var showDiscardDialog = false
    @State private var routeName = ""

    private var totalDistanceMeters: Double {
        guard recordedPoints.count >= 2 else { return 0 }
        var sum = 0.0
        for i in 0..<(recordedPoints.count - 1) {
            sum += GeoMath.haversineMeters(
                lat1: recordedPoints[i].latitude, lon1: recordedPoints[i].longitude,
                lat2: recordedPoints[i + 1].latitude, lon2: recordedPoints[i + 1].longitude
            )
        }
        return sum
    }

    private var stopCount: Int { recordedPoints.filter(\.isBusStop).count }
    private var currentSpeedKmh: Int { Int((max(0, gps.currentLocation?.speed ?? 0) * 3.6).rounded()) }

    var body: some View {
        ZStack {
            // Full-Screen Live MapLibre Map ALWAYS visible!
            MapLibreRecorderView(
                recordedPoints: recordedPoints,
                currentLocation: gps.currentLocation,
                isDark: isDarkMap,
                recenterTrigger: recenterTrigger
            )
            .ignoresSafeArea(edges: .top)

            VStack(spacing: 0) {
                // Floating Top Glass Telemetry Cockpit
                VStack(spacing: 10) {
                    HStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(isRecording ? (isPaused ? TransitColor.amber : TransitColor.red) : TransitColor.emerald)
                                .frame(width: 10, height: 10)
                            Text(isRecording ? (isPaused ? "PAUSIERT" : "AUFNAHME LÄUFT") : "LINIE AUFZEICHNEN")
                                .font(.caption.weight(.black))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        Text(formatElapsed(elapsedSeconds))
                            .font(.headline.weight(.black))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Button { isDarkMap.toggle() } label: {
                            Image(systemName: isDarkMap ? "sun.max.fill" : "moon.stars.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(7)
                                .background(.white.opacity(0.16), in: Circle())
                        }
                    }

                    HStack(spacing: 8) {
                        telemetryPill(value: "\(currentSpeedKmh)", unit: "km/h", accent: Color.cyan)
                        telemetryPill(value: GeoMath.formatDistanceDE(totalDistanceMeters), unit: "Strecke", accent: TransitColor.blueLight)
                        telemetryPill(value: "\(stopCount)", unit: "Haltestellen", accent: TransitColor.haltestelleYellow)
                        telemetryPill(value: "\(recordedPoints.count)", unit: "GPS", accent: TransitColor.emerald)
                    }
                }
                .padding(12)
                .background(TransitColor.navy.opacity(0.92), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 12)
                .padding(.top, 8)

                Spacer()

                // Right-side Recenter button
                HStack {
                    Spacer()
                    Button { recenterTrigger += 1 } label: {
                        Image(systemName: "location.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(TransitColor.navy.opacity(0.92), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                            .shadow(radius: 6)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

                // Floating Bottom Bus Cockpit Dock
                VStack(spacing: 10) {
                    if isRecording {
                        Button {
                            pendingStopName = "Haltestelle \(stopCount + 1)"
                            showStopNameDialog = true
                        } label: {
                            HStack(spacing: 10) {
                                HaltestelleBadge(size: 24)
                                Text("Haltestelle setzen")
                                    .font(.headline.weight(.black))
                                    .foregroundStyle(.black)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(TransitColor.haltestelleYellow, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .disabled(isPaused)

                        HStack(spacing: 10) {
                            Button {
                                isPaused.toggle()
                            } label: {
                                Label(isPaused ? "Weiter" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                            }

                            Button {
                                showSaveDialog = true
                            } label: {
                                Label("Speichern", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(TransitColor.emerald, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .disabled(recordedPoints.count < 2)

                            Button {
                                showDiscardDialog = true
                            } label: {
                                Image(systemName: "trash.fill")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 42)
                                    .background(TransitColor.red, in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    } else {
                        Button {
                            startRecording()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "record.circle.fill")
                                    .font(.title3)
                                Text("Aufnahme starten")
                                    .font(.headline.weight(.black))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(TransitColor.blue, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }
                .padding(12)
                .background(TransitColor.navy.opacity(0.92), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .onAppear {
            gps.startGPS()
        }
        .onDisappear {
            if !isRecording { gps.stopAll() }
        }
        .onReceive(gps.$currentLocation.compactMap { $0 }) { loc in
            guard isRecording && !isPaused else { return }
            if let last = recordedPoints.last {
                let dist = GeoMath.haversineMeters(lat1: last.latitude, lon1: last.longitude, lat2: loc.coordinate.latitude, lon2: loc.coordinate.longitude)
                if dist < 5.0 { return }
            }
            recordedPoints.append(RoutePoint(
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                speed: Float(max(0, loc.speed))
            ))
        }
        .alert("Haltestelle benennen", isPresented: $showStopNameDialog) {
            TextField("Name der Haltestelle", text: $pendingStopName)
            Button("Speichern") { addBusStop(name: pendingStopName) }
            Button("Abbrechen", role: .cancel) {}
        }
        .alert("Linie speichern", isPresented: $showSaveDialog) {
            TextField("z. B. Linie 433: Bahnhof → Zentrum", text: $routeName)
            Button("Speichern") { Task { await saveAndReset() } }
            Button("Abbrechen", role: .cancel) {}
        }
        .alert("Aufnahme verwerfen?", isPresented: $showDiscardDialog) {
            Button("Verwerfen", role: .destructive) { resetRecording() }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    private func telemetryPill(value: String, unit: String, accent: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.black))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(unit)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func startRecording() {
        recordedPoints = []
        elapsedSeconds = 0
        isPaused = false
        isRecording = true
        gps.startGPS()
        if let loc = gps.currentLocation {
            recordedPoints.append(RoutePoint(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude))
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if isRecording && !isPaused { elapsedSeconds += 1 }
        }
    }

    private func addBusStop(name: String) {
        let coord = gps.currentLocation?.coordinate ?? recordedPoints.last?.coordinate ?? CLLocationCoordinate2D(latitude: 52.375, longitude: 8.630)
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        recordedPoints.append(RoutePoint(
            latitude: coord.latitude,
            longitude: coord.longitude,
            speed: Float(max(0, gps.currentLocation?.speed ?? 0)),
            isBusStop: true,
            busStopName: clean.isEmpty ? "Haltestelle \(stopCount + 1)" : clean
        ))
    }

    private func saveAndReset() async {
        let name = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Aufgenommene Linie" : name
        let route = BusRoute(name: finalName, description: "Aufgenommen auf iPhone", points: recordedPoints)
        await appState.saveRoute(route)
        resetRecording()
    }

    private func resetRecording() {
        timer?.invalidate()
        timer = nil
        isRecording = false
        isPaused = false
        recordedPoints = []
        elapsedSeconds = 0
        routeName = ""
    }

    private func formatElapsed(_ sec: Int) -> String {
        String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}
