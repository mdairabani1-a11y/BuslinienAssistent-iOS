import SwiftUI

enum RouteFilter: String, CaseIterable {
    case all = "Alle"
    case favorites = "Favoriten"
    case imported = "Importiert"
    case recorded = "Aufgenommen"
}

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var searchText = ""
    @State private var selectedFilter: RouteFilter = .all
    @State private var showImportSheet = false

    private var filteredRoutes: [BusRoute] {
        appState.routes.filter { route in
            let matchesSearch = searchText.trimmingCharacters(in: .whitespaces).isEmpty ||
                route.name.localizedCaseInsensitiveContains(searchText) ||
                route.description.localizedCaseInsensitiveContains(searchText)
            guard matchesSearch else { return false }
            switch selectedFilter {
            case .all: return true
            case .favorites: return appState.favoriteRouteIds.contains(route.id)
            case .imported: return route.isImported
            case .recorded: return !route.isImported
            }
        }
    }

    private var lastUsedRoute: BusRoute? {
        guard let id = appState.lastUsedRouteId else { return nil }
        return appState.routes.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Driver Dispatch Hero Header
                    HStack {
                        HStack(spacing: 10) {
                            HaltestelleBadge(size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Buslinien Assistent")
                                    .font(.title3.weight(.black))
                                Text(appState.userProfile?.displayName.isEmpty == false ? "Fahrer: \(appState.userProfile!.displayName)" : "Dienstbereit")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            showImportSheet = true
                        } label: {
                            Label("Import", systemImage: "square.and.arrow.down.fill")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TransitColor.blue)

                        Button {
                            Task { await appState.hydrateAndSync(showRestoreBanner: true) }
                        } label: {
                            if appState.isSyncing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.body.weight(.bold))
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    // Resume Last Line Card
                    if let last = lastUsedRoute {
                        TransitCard(accentColor: TransitColor.emerald) {
                            HStack {
                                TransitStatusPill(text: "Zuletzt gefahren", color: TransitColor.emerald, icon: "play.fill")
                                Spacer()
                                TransitLineBadge(lineNumber: last.lineBadge, accentColor: TransitColor.blue, compact: true)
                            }
                            Text(last.routeBodyName)
                                .font(.headline.bold())
                                .lineLimit(2)
                            HStack(spacing: 12) {
                                Label("\(last.stopCount) H", systemImage: "mappin.and.ellipse")
                                Label(GeoMath.formatDistanceDE(last.calculateTotalDistanceMeters()), systemImage: "road.lanes")
                                Label("~\(last.estimatedDurationMinutes) Min", systemImage: "clock")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                            Button {
                                appState.startDriving(route: last)
                            } label: {
                                Label("Weiterfahren", systemImage: "location.north.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(TransitColor.emerald)
                        }
                    }

                    // Search & Filter Pills
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Linie oder Stadt suchen…", text: $searchText)
                    }
                    .padding(11)
                    .background(scheme == .dark ? TransitColor.cardDark : TransitColor.cardLight, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(scheme == .dark ? TransitColor.borderDark : TransitColor.borderLight))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(RouteFilter.allCases, id: \.self) { filter in
                                Button {
                                    selectedFilter = filter
                                } label: {
                                    Text(filter.rawValue)
                                        .font(.caption.bold())
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            selectedFilter == filter ? TransitColor.blue : (scheme == .dark ? TransitColor.cardDark : TransitColor.cardLight),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(selectedFilter == filter ? .white : .primary)
                                }
                            }
                        }
                    }

                    // Route Timetable Plates
                    if filteredRoutes.isEmpty {
                        TransitCard {
                            VStack(spacing: 10) {
                                Image(systemName: "bus")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("Keine Linien gefunden")
                                    .font(.headline)
                                Text("Importiere eine Buslinie aus OpenStreetMap oder zeichne eine neue Strecke auf.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        }
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(filteredRoutes) { route in
                                RoutePlateCard(route: route)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background((scheme == .dark ? TransitColor.navy : TransitColor.bgLight).ignoresSafeArea())
            .refreshable {
                await appState.hydrateAndSync(showRestoreBanner: true)
            }
            .sheet(isPresented: $showImportSheet) {
                OSMImportSheet()
                    .environmentObject(appState)
            }
        }
    }
}

private struct RoutePlateCard: View {
    @EnvironmentObject private var appState: AppState
    let route: BusRoute
    @State private var showDetails = false

    private var shareText: String {
        guard let data = try? JSONEncoder().encode(route),
              let json = String(data: data, encoding: .utf8) else { return route.name }
        return "Buslinien Assistent — \(route.name)\n\(json)"
    }

    var body: some View {
        let isFav = appState.favoriteRouteIds.contains(route.id)
        TransitCard(accentColor: isFav ? TransitColor.amber : TransitColor.blue) {
            HStack(alignment: .top, spacing: 10) {
                TransitLineBadge(lineNumber: route.lineBadge)
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.routeBodyName)
                        .font(.headline.bold())
                        .lineLimit(2)
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            HaltestelleBadge(size: 16)
                            Text("\(route.stopCount)")
                        }
                        Text("·")
                        Text(GeoMath.formatDistanceDE(route.calculateTotalDistanceMeters()))
                        Text("·")
                        Text("~\(route.estimatedDurationMinutes) Min")
                    }
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    appState.toggleFavorite(routeId: route.id)
                } label: {
                    Image(systemName: isFav ? "star.fill" : "star")
                        .foregroundStyle(isFav ? TransitColor.amber : .secondary)
                }
                Menu {
                    Button { showDetails = true } label: {
                        Label("Haltestellen & Details", systemImage: "list.bullet")
                    }
                    ShareLink(item: shareText) {
                        Label("Linie teilen", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        Task { await appState.deleteRoute(id: route.id) }
                    } label: {
                        Label("Linie löschen", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    appState.startDriving(route: route)
                } label: {
                    Label("Fahrt starten", systemImage: "location.north.fill")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TransitColor.blue)

                Button { showDetails = true } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.subheadline.bold())
                }
                .buttonStyle(.bordered)
            }
        }
        .sheet(isPresented: $showDetails) {
            RouteDetailsSheet(route: route)
                .environmentObject(appState)
        }
    }
}

private struct RouteDetailsSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let route: BusRoute

    var body: some View {
        let stops = route.points.filter(\.isBusStop)
        NavigationStack {
            List {
                Section("Übersicht") {
                    LabeledContent("Linie", value: route.lineBadge)
                    LabeledContent("Strecke", value: GeoMath.formatDistanceDE(route.calculateTotalDistanceMeters()))
                    LabeledContent("Fahrzeit (ca.)", value: "\(route.estimatedDurationMinutes) Min")
                    LabeledContent("Haltestellen", value: "\(stops.count)")
                    LabeledContent("Ampeln", value: "\(route.trafficSignals?.count ?? 0)")
                }
                Section("Haltestellen (\(stops.count))") {
                    if stops.isEmpty {
                        Text("Keine Haltestellen markiert.").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(stops.enumerated()), id: \.offset) { idx, stop in
                            HStack(spacing: 10) {
                                HaltestelleBadge(size: 20)
                                Text(stop.busStopName ?? "Haltestelle \(idx + 1)")
                            }
                        }
                    }
                }
            }
            .navigationTitle(route.routeBodyName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Starten") {
                        dismiss()
                        appState.startDriving(route: route)
                    }.bold()
                }
            }
        }
    }
}

private struct OSMImportSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var city = ""
    @State private var lineRef = ""
    @State private var isLoading = false
    @State private var isDiscovering = false
    @State private var discoveredLines: [RouteRepository.DiscoveredBusLine] = []
    @State private var statusText: String? = nil

    private let quickCities = ["Espelkamp", "Lübbecke", "Minden", "Bielefeld", "Herford", "Osnabrück"]

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Stadt wählen oder eingeben") {
                    TextField("Stadt (z. B. Espelkamp, Minden, Berlin)", text: $city)
                        .autocorrectionDisabled()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickCities, id: \.self) { c in
                                Button(c) {
                                    city = c
                                    Task { await discoverLines() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                    Button {
                        Task { await discoverLines() }
                    } label: {
                        HStack {
                            if isDiscovering { ProgressView() }
                            Label("Verfügbare Buslinien in dieser Stadt suchen", systemImage: "magnifyingglass")
                                .font(.subheadline.bold())
                        }
                    }
                    .disabled(isDiscovering || city.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if !discoveredLines.isEmpty {
                    Section("Gefundene Linien in \(city) (\(discoveredLines.count))") {
                        ForEach(discoveredLines) { item in
                            Button {
                                lineRef = item.ref
                                Task { await runImport(targetLine: item.ref) }
                            } label: {
                                HStack(spacing: 10) {
                                    TransitLineBadge(lineNumber: item.ref, compact: true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.sampleName)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(item.variantCount) Richtung(en)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundStyle(TransitColor.blue)
                                }
                            }
                            .disabled(isLoading)
                        }
                    }
                }

                Section("2. Oder Liniennummer direkt importieren") {
                    TextField("Liniennummer (z. B. 433, 465, 505)", text: $lineRef)
                    Button {
                        Task { await runImport(targetLine: lineRef) }
                    } label: {
                        HStack {
                            if isLoading { ProgressView() }
                            Text("Linie herunterladen & synchronisieren")
                                .fontWeight(.bold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isLoading || city.trimmingCharacters(in: .whitespaces).isEmpty || lineRef.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if let statusText {
                    Section("Status") {
                        Text(statusText).font(.footnote)
                    }
                }
            }
            .navigationTitle("Buslinie importieren")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
    }

    private func discoverLines() async {
        isDiscovering = true
        statusText = "Suche verfügbare Buslinien in \(city)…"
        do {
            discoveredLines = try await RouteRepository.shared.discoverBusLinesInCity(city)
            statusText = discoveredLines.isEmpty
                ? "Keine Buslinien für \(city) gefunden. Prüfe die Schreibweise."
                : "\(discoveredLines.count) Buslinien gefunden — tippe einfach auf eine Linie zum Import!"
        } catch {
            statusText = "Fehler bei der Suche: \(error.localizedDescription)"
        }
        isDiscovering = false
    }

    private func runImport(targetLine: String) async {
        isLoading = true
        statusText = "Lade Linie \(targetLine) aus OpenStreetMap…"
        do {
            let found = try await RouteRepository.shared.importBusLineFromOSM(city: city, lineRef: targetLine)
            appState.routes = await RouteRepository.shared.loadLocalRoutes()
            if found.isEmpty {
                statusText = "Keine passende Buslinie \(targetLine) in \(city) gefunden."
            } else {
                statusText = "✅ \(found.count) Richtung(en) von Linie \(targetLine) gespeichert & synchronisiert!"
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                dismiss()
            }
        } catch {
            statusText = "Fehler beim Import: \(error.localizedDescription)"
        }
        isLoading = false
    }
}
