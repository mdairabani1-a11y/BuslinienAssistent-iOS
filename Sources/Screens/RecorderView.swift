import SwiftUI
import CoreLocation

struct RecorderView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @StateObject private var gps = DrivingLocationProvider()
    @State private var isRecording = false
    @State private var isPaused = false
    @State private var recordedPoints: [RoutePoint] = []
    @State private var elapsedSeconds: Int = 0
    @State private var timer: Timer? = nil

    @State private var showStopNameDialog = false
    @State private var pendingStopName = ""
    @State private var showSaveDialog = false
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // ÖPNV Telemetry Cockpit Header
                TransitCard(accentColor: isRecording ? (isPaused ? TransitColor.amber : TransitColor.red) : TransitColor.blue) {
                    HStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(isRecording ? (isPaused ? TransitColor.amber : TransitColor.red) : .secondary)
                                .frame(width: 11, height: 11)
                            Text(isRecording ? (isPaused ? "Pausiert" : "Aufnahme läuft") : "Bereit zur Aufnahme")
                                .font(.headline.bold())
                        }
                        Spacer()
                        Text(formatElapsed(elapsedSeconds))
                            .font(.title3.weight(.black))
                            .monospacedDigit()
                    }

                    HStack(spacing: 10) {
                        TransitMetricTile(
                            label: "Strecke",
                            value: GeoMath.formatDistanceDE(totalDistanceMeters),
                            icon: "road.lanes",
                            accentColor: TransitColor.blue
                        )
                        TransitMetricTile(
                            label: "Haltestellen",
                            value: "\(stopCount)",
                            icon: "mappin.and.ellipse",
                            accentColor: TransitColor.haltestelleGreen
                        )
                        TransitMetricTile(
                            label: "Punkte",
                            value: "\(recordedPoints.count)",
                            icon: "point.topleft.down.curvedto.point.bottomright.up",
                            accentColor: TransitColor.emerald
                        )
                    }
                }

                // Live Preview Map when points exist
                if recordedPoints.count >= 2 {
                    MapLibreDrivingView(
                        route: BusRoute(name: "Aufnahme", points: recordedPoints),
                        location: gps.currentLocation,
                        matchedDistanceMeters: totalDistanceMeters,
                        isDark: scheme == .dark,
                        is3D: false,
                        vehicleStyle: .modernBus,
                        recenterTrigger: recordedPoints.count,
                        overviewTrigger: 0
                    )
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                } else {
                    Spacer()
                    VStack(spacing: 10) {
                        HaltestelleBadge(size: 56)
                        Text("Neue Buslinie aufzeichnen")
                            .font(.title3.bold())
                        Text("Starte die Aufnahme und markiere unterwegs jede Haltestelle per Knopfdruck. Nach dem Speichern wird die Linie automatisch mit deinem Konto synchronisiert.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    Spacer()
                }

                // Bottom Floating Bus Cockpit Dock
                VStack(spacing: 10) {
                    if isRecording {
                        Button {
                            pendingStopName = "Haltestelle \(stopCount + 1)"
                            showStopNameDialog = true
                        } label: {
                            HStack(spacing: 10) {
                                HaltestelleBadge(size: 24)
                                Text("Haltestelle setzen")
                                    .font(.headline.bold())
                                    .foregroundStyle(.black)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(TransitColor.haltestelleYellow, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .disabled(isPaused || gps.currentLocation == nil)

                        HStack(spacing: 12) {
                            Button {
                                isPaused.toggle()
                            } label: {
                                Label(isPaused ? "Fortsetzen" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                showSaveDialog = true
                            } label: {
                                Label("Speichern", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(TransitColor.emerald)
                            .disabled(recordedPoints.count < 2)
                        }
                    } else {
                        Button {
                            startRecording()
                        } label: {
                            Label("Aufnahme starten", systemImage: "record.circle.fill")
                                .font(.headline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TransitColor.blue)
                    }
                }
            }
            .padding(16)
            .background((scheme == .dark ? TransitColor.navy : TransitColor.bgLight).ignoresSafeArea())
            .navigationTitle("Linie aufnehmen")
            .onReceive(gps.$currentLocation.compactMap { $0 }) { loc in
                guard isRecording && !isPaused else { return }
                if let last = recordedPoints.last {
                    let dist = GeoMath.haversineMeters(lat1: last.latitude, lon1: last.longitude, lat2: loc.coordinate.latitude, lon2: loc.coordinate.longitude)
                    if dist < 6.0 { return }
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
                Button("Speichern") {
                    Task { await saveAndReset() }
                }
                Button("Abbrechen", role: .cancel) {}
            }
        }
    }

    private func startRecording() {
        recordedPoints = []
        elapsedSeconds = 0
        isPaused = false
        isRecording = true
        gps.startGPS()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if isRecording && !isPaused { elapsedSeconds += 1 }
        }
    }

    private func addBusStop(name: String) {
        guard let loc = gps.currentLocation else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        recordedPoints.append(RoutePoint(
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            speed: Float(max(0, loc.speed)),
            isBusStop: true,
            busStopName: clean.isEmpty ? "Haltestelle \(stopCount + 1)" : clean
        ))
    }

    private func saveAndReset() async {
        let name = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Aufgenommene Linie" : name
        let route = BusRoute(
            name: finalName,
            description: "Aufgenommen auf iPhone",
            points: recordedPoints
        )
        await appState.saveRoute(route)
        timer?.invalidate()
        timer = nil
        gps.stopAll()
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
