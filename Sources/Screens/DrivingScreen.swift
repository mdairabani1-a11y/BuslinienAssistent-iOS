import SwiftUI
import CoreLocation

struct DrivingScreen: View {
    @EnvironmentObject private var appState: AppState
    let route: BusRoute

    @StateObject private var locationProvider = DrivingLocationProvider()
    @State private var engine: NavigationEngine? = nil
    @State private var voice = VoiceGuidance()
    @State private var snapshot: NavigationSnapshot? = nil

    @State private var isDarkMap = true
    @State private var is3D = true
    @State private var isVoiceEnabled = true
    @State private var vehicleStyle: VehicleIconStyle = .navigationDart
    @State private var recenterTrigger = 0
    @State private var overviewTrigger = 0

    @State private var showStopsSheet = false
    @State private var showControlsSheet = false
    @State private var showReportSheet = false
    @State private var showIncidentSheet = false
    @State private var showEndSuggestions = false
    @State private var incidentToast: String? = nil

    var body: some View {
        ZStack {
            MapLibreDrivingView(
                route: route,
                location: locationProvider.currentLocation,
                matchedDistanceMeters: snapshot?.matchedDistanceMeters ?? 0,
                isDark: isDarkMap,
                is3D: is3D,
                vehicleStyle: vehicleStyle,
                recenterTrigger: recenterTrigger,
                overviewTrigger: overviewTrigger
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Flagship Top Maneuver Banner + Left-Attached Danach Tab
                maneuverBanner
                    .padding(.horizontal, 12)
                    .padding(.top, 6)

                Spacer()

                // Floating Left SpeedPanel & Right Quick Actions
                HStack(alignment: .bottom) {
                    speedPanel
                    Spacer()
                    VStack(spacing: 10) {
                        floatingMapButton(icon: "location.fill") { recenterTrigger += 1 }
                        floatingMapButton(icon: "ellipsis") { showControlsSheet = true }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

                // Ultra-Slim Bottom Bar (Google Maps / TomTom GO style)
                slimBottomBar
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }

            if let toast = incidentToast {
                VStack {
                    Text(toast)
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(TransitColor.navy.opacity(0.94), in: Capsule())
                        .padding(.top, 100)
                    Spacer()
                }
            }

            if showEndSuggestions {
                EndOfLineSuggestionsOverlay(
                    currentRoute: route,
                    allRoutes: appState.routes,
                    onPick: { nextRoute in
                        showEndSuggestions = false
                        appState.startDriving(route: nextRoute)
                    },
                    onHome: {
                        showEndSuggestions = false
                        appState.stopDriving()
                    },
                    onDismiss: { showEndSuggestions = false }
                )
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            let eng = NavigationEngine(route: route)
            engine = eng
            locationProvider.onSimulationFinished = {
                showEndSuggestions = true
            }
            locationProvider.startGPS()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            locationProvider.stopAll()
            voice.stop()
        }
        .onReceive(locationProvider.$currentLocation.compactMap { $0 }) { loc in
            guard let eng = engine else { return }
            let snap = eng.update(location: loc, simulatedDistance: locationProvider.simulatedDistanceMeters)
            snapshot = snap
            if let prompt = snap.voicePrompt, isVoiceEnabled {
                voice.speak(prompt)
            }
        }
        .sheet(isPresented: $showStopsSheet) {
            DrivingStopsSheet(route: route, currentOrdinal: snapshot?.nextStopOrdinal ?? 0)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showControlsSheet) {
            DrivingQuickControlsSheet(
                is3D: $is3D,
                isDarkMap: $isDarkMap,
                vehicleStyle: $vehicleStyle,
                isSimulating: locationProvider.isSimulating,
                simSpeed: locationProvider.simSpeedMultiplier,
                onOverview: { overviewTrigger += 1; showControlsSheet = false },
                onToggleSim: {
                    if locationProvider.isSimulating {
                        locationProvider.startGPS()
                    } else {
                        engine?.reset()
                        locationProvider.startSimulation(route: route)
                    }
                    showControlsSheet = false
                },
                onCycleSpeed: { locationProvider.cycleSimSpeed() },
                onTrafficReport: { showControlsSheet = false; showIncidentSheet = true },
                onReport: { showControlsSheet = false; showReportSheet = true }
            )
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showIncidentSheet) {
            IncidentReportSheet { label in
                showIncidentSheet = false
                incidentToast = "Verkehrsmeldung gesendet: \(label)"
                Task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    incidentToast = nil
                }
            }
            .presentationDetents([.height(310)])
        }
        .sheet(isPresented: $showReportSheet) {
            QuickProblemReportSheet(route: route, location: locationProvider.currentLocation)
                .environmentObject(appState)
        }
    }

    private var maneuverBanner: some View {
        let rb = snapshot?.nextRoundabout
        let turn = snapshot?.nextTurn
        let useRB = NavigationEngine.isRoundaboutPriority(roundabout: rb, turn: turn)
        let isOff = snapshot?.isOffRoute == true

        let distText: String
        let titleText: String
        let iconName: String

        if isOff {
            distText = GeoMath.formatDistanceDE(snapshot?.distanceFromRouteMeters ?? 0)
            titleText = "Zurück zur Linie"
            iconName = "arrow.uturn.left.circle.fill"
        } else if useRB, let (r, d) = rb {
            distText = GeoMath.formatDistanceDE(d)
            let exitLabel = r.exitNumber.map { "\($0). Ausfahrt" } ?? "Ausfahrt"
            titleText = r.exitStreetName.map { "Kreisverkehr · \(exitLabel) → \($0)" } ?? "Kreisverkehr · \(exitLabel)"
            iconName = "arrow.triangle.2.circlepath.circle.fill"
        } else if let (t, d) = turn {
            distText = GeoMath.formatDistanceDE(d)
            let dirText = t.direction.isRight ? "Rechts abbiegen" : "Links abbiegen"
            titleText = t.nextStreetName.map { "\(dirText) · \($0)" } ?? dirText
            iconName = t.direction.isRight ? "arrow.turn.up.right" : "arrow.turn.up.left"
        } else {
            distText = GeoMath.formatDistanceDE(snapshot?.remainingDistanceMeters ?? route.calculateTotalDistanceMeters())
            titleText = snapshot?.currentStreetName ?? route.routeBodyName
            iconName = "arrow.up"
        }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: iconName)
                    .font(.system(size: 30, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(distText)
                        .font(.system(size: 28, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(titleText)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(2)
                }
                Spacer()
                Button {
                    isVoiceEnabled.toggle()
                    voice.isEnabled = isVoiceEnabled
                    if !isVoiceEnabled { voice.stop() }
                } label: {
                    Image(systemName: isVoiceEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.body.bold())
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(0.22), in: Circle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                LinearGradient(
                    colors: isOff
                        ? [Color(red: 0.78, green: 0.16, blue: 0.16), Color(red: 0.64, green: 0.11, blue: 0.11)]
                        : [Color(red: 0.04, green: 0.43, blue: 0.31), Color(red: 0.03, green: 0.33, blue: 0.24)],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.32), radius: 10, y: 4)

            if let danach = snapshot?.nextNextText, !isOff {
                HStack(spacing: 6) {
                    Text("Danach")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(Color(red: 0.65, green: 0.95, blue: 0.82))
                    Text(danach)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(red: 0.02, green: 0.23, blue: 0.16), in: UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14))
                .padding(.leading, 14)
            }
        }
    }

    private var speedPanel: some View {
        let speed = snapshot?.speedKmh ?? 0
        let limit = snapshot?.speedLimitKmh
        let exceeded = (limit != nil && limit! > 0 && speed > limit! + 5)

        return VStack(spacing: 6) {
            if let limit, limit > 0 {
                Text("\(limit)")
                    .font(.system(size: 13, weight: .black))
                    .foregroundStyle(.black)
                    .frame(width: 36, height: 36)
                    .background(.white, in: Circle())
                    .overlay(Circle().strokeBorder(Color(red: 0.83, green: 0.18, blue: 0.18), lineWidth: 3.5))
            }
            VStack(spacing: 0) {
                Text("\(speed)")
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .monospacedDigit()
                Text("km/h")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(exceeded ? .white : (isDarkMap ? .white : .black))
            .frame(width: 60, height: 60)
            .background(exceeded ? TransitColor.red : (isDarkMap ? TransitColor.cardDark.opacity(0.95) : .white.opacity(0.95)), in: Circle())
            .overlay(Circle().strokeBorder(exceeded ? .white : .white.opacity(0.25), lineWidth: 1.5))
            .shadow(radius: 6)
        }
    }

    private var slimBottomBar: some View {
        VStack(spacing: 0) {
            // Single-line Next Haltestelle strip
            if let stopName = snapshot?.nextStopName {
                Button { showStopsSheet = true } label: {
                    HStack(spacing: 7) {
                        HaltestelleBadge(size: 20)
                        Text(stopName)
                            .font(.caption.bold())
                            .foregroundStyle(isDarkMap ? .white : .black)
                            .lineLimit(1)
                        Spacer()
                        if let d = snapshot?.nextStopDistanceMeters {
                            Text(GeoMath.formatDistanceDE(d))
                                .font(.caption.bold())
                                .monospacedDigit()
                                .foregroundStyle(TransitColor.emerald)
                        }
                        TransitLineBadge(lineNumber: route.lineBadge, compact: true)
                        Text("\((snapshot?.nextStopOrdinal ?? 0) + 1)/\(max(1, snapshot?.totalStops ?? 1))")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.up")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(isDarkMap ? TransitColor.surfaceDark : Color(red: 0.94, green: 0.96, blue: 0.98))
                }
            }

            // Single-line ETA + Remaining + Exit button
            HStack {
                HStack(spacing: 8) {
                    Text("\(snapshot?.etaMinutes ?? route.estimatedDurationMinutes) Min")
                        .font(.title3.weight(.heavy))
                        .monospacedDigit()
                        .foregroundStyle(TransitColor.emerald)
                    Text("\(GeoMath.formatDistanceDE(snapshot?.remainingDistanceMeters ?? route.calculateTotalDistanceMeters())) · \(snapshot?.arrivalClock ?? "--:--")")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    appState.stopDriving()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.black))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(TransitColor.red, in: Circle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isDarkMap ? TransitColor.cardDark.opacity(0.96) : .white.opacity(0.97))
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }

    private func floatingMapButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.bold))
                .foregroundStyle(isDarkMap ? .white : .black)
                .frame(width: 44, height: 44)
                .background(isDarkMap ? TransitColor.cardDark.opacity(0.92) : .white.opacity(0.94), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                .shadow(radius: 6)
        }
    }
}

private struct DrivingStopsSheet: View {
    let route: BusRoute
    let currentOrdinal: Int

    var body: some View {
        let stops = route.points.filter(\.isBusStop)
        NavigationStack {
            List(Array(stops.enumerated()), id: \.offset) { idx, stop in
                HStack(spacing: 12) {
                    if idx == currentOrdinal {
                        HaltestelleBadge(size: 24)
                    } else if idx < currentOrdinal {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Circle().strokeBorder(TransitColor.blue, lineWidth: 2).frame(width: 14, height: 14).padding(.horizontal, 5)
                    }
                    Text(stop.busStopName ?? "Haltestelle \(idx + 1)")
                        .font(idx == currentOrdinal ? .headline.bold() : .body)
                        .foregroundStyle(idx < currentOrdinal ? .secondary : .primary)
                }
            }
            .navigationTitle("Haltestellen (\(stops.count))")
        }
    }
}

private struct DrivingQuickControlsSheet: View {
    @Binding var is3D: Bool
    @Binding var isDarkMap: Bool
    @Binding var vehicleStyle: VehicleIconStyle
    let isSimulating: Bool
    let simSpeed: Double
    let onOverview: () -> Void
    let onToggleSim: () -> Void
    let onCycleSpeed: () -> Void
    let onTrafficReport: () -> Void
    let onReport: () -> Void

    var body: some View {
        NavigationStack {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                tile(title: is3D ? "3D Ansicht" : "2D Ansicht", icon: "view.3d", active: is3D) { is3D.toggle() }
                tile(title: isDarkMap ? "Nacht" : "Tag", icon: isDarkMap ? "moon.stars.fill" : "sun.max.fill", active: isDarkMap) { isDarkMap.toggle() }
                tile(title: "Übersicht", icon: "map.fill", active: false, action: onOverview)
                tile(title: vehicleStyle == .modernBus ? "Bus 3D" : "Pfeil 3D", icon: "bus.fill", active: vehicleStyle == .modernBus) {
                    vehicleStyle = vehicleStyle == .modernBus ? .navigationDart : .modernBus
                }
                tile(title: "Stau / Vorfall", icon: "exclamationmark.triangle.fill", active: false, action: onTrafficReport)
                tile(title: "Melden", icon: "flag.fill", active: false, action: onReport)
                tile(title: isSimulating ? "Stop Sim" : "Start Sim", icon: isSimulating ? "stop.fill" : "play.fill", active: isSimulating, action: onToggleSim)
                if isSimulating {
                    tile(title: "Tempo \(Int(simSpeed))x", icon: "gauge.with.needle.fill", active: true, action: onCycleSpeed)
                }
            }
            .padding(16)
            .navigationTitle("Kartenoptionen")
        }
    }

    private func tile(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title2.bold())
                Text(title)
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(active ? TransitColor.blue.opacity(0.18) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(active ? TransitColor.blue : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}

private struct QuickProblemReportSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let route: BusRoute
    let location: CLLocation?

    @State private var type = "Falscher Abbiegehinweis"
    @State private var description = ""
    @State private var sending = false

    let types = ["Falscher Abbiegehinweis", "Kreisverkehr fehlt", "Haltestelle falsch", "Baustelle / Umleitung", "Sonstiges"]

    var body: some View {
        NavigationStack {
            Form {
                Picker("Art der Meldung", selection: $type) {
                    ForEach(types, id: \.self) { Text($0) }
                }
                TextField("Beschreibung…", text: $description, axis: .vertical)
                    .lineLimit(3...6)
                Button {
                    Task { await send() }
                } label: {
                    if sending { ProgressView() } else { Text("Meldung senden").bold() }
                }
                .disabled(sending || description.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .navigationTitle("Problem melden")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
        }
    }

    private func send() async {
        sending = true
        let report = ProblemReport(
            userId: appState.userProfile?.uid ?? "",
            userEmail: appState.userProfile?.email ?? "",
            routeId: route.id,
            routeName: route.name,
            type: type,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            latitude: location?.coordinate.latitude,
            longitude: location?.coordinate.longitude
        )
        _ = await RouteRepository.shared.submitProblemReport(report)
        sending = false
        dismiss()
    }
}

private struct IncidentReportSheet: View {
    let onReport: (String) -> Void
    private let items: [(String, String, Color)] = [
        ("Gesperrte Straße", "nosign", TransitColor.red),
        ("Stau", "car.2.fill", TransitColor.amber),
        ("Unfall", "exclamationmark.triangle.fill", Color.orange),
        ("Baustelle", "wrench.and.screwdriver.fill", TransitColor.haltestelleYellow)
    ]

    var body: some View {
        NavigationStack {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(items, id: \.0) { label, icon, color in
                    Button { onReport(label) } label: {
                        VStack(spacing: 8) {
                            Image(systemName: icon)
                                .font(.title2.bold())
                                .foregroundStyle(color)
                            Text(label)
                                .font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(color.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .navigationTitle("Verkehrsmeldung")
        }
    }
}

private struct EndOfLineSuggestionsOverlay: View {
    let currentRoute: BusRoute
    let allRoutes: [BusRoute]
    let onPick: (BusRoute) -> Void
    let onHome: () -> Void
    let onDismiss: () -> Void

    private var suggestions: [(BusRoute, Double)] {
        guard let endPt = currentRoute.points.last else { return [] }
        return allRoutes
            .filter { $0.id != currentRoute.id && !$0.points.isEmpty }
            .map { r in
                let st = r.points[0]
                let d = GeoMath.haversineMeters(lat1: endPt.latitude, lon1: endPt.longitude, lat2: st.latitude, lon2: st.longitude)
                return (r, d)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(3)
            .map { $0 }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: onDismiss)
            TransitCard(accentColor: TransitColor.emerald) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ende der Linie").font(.title3.weight(.black))
                        Text("Wie geht's weiter?").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                    }
                }
                if suggestions.isEmpty {
                    Text("Keine weiteren Linien gespeichert.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(suggestions, id: \.0.id) { cand, meters in
                        Button { onPick(cand) } label: {
                            HStack(spacing: 10) {
                                TransitLineBadge(lineNumber: cand.lineBadge, compact: true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cand.routeBodyName).font(.subheadline.bold()).lineLimit(1)
                                    Text(meters < 300 ? "Startet hier — Rückfahrt?" : "Start \(GeoMath.formatDistanceDE(meters)) entfernt")
                                        .font(.caption)
                                        .foregroundStyle(meters < 300 ? TransitColor.emerald : .secondary)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(TransitColor.emerald)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Zur Startseite", action: onHome)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }
}
