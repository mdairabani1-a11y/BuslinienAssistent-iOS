import SwiftUI

struct DienstplanView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var showEditor = false
    @State private var editingPlan: Dienstplan? = nil

    private let weekdayLabels = [(1, "Mo"), (2, "Di"), (3, "Mi"), (4, "Do"), (5, "Fr"), (6, "Sa"), (7, "So")]

    private var todayIsoWeekday: Int {
        let cal = Calendar(identifier: .iso8601)
        let wd = cal.component(.weekday, from: Date())
        return wd == 1 ? 7 : wd - 1
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let todayPlan = appState.dienstplans.first(where: { $0.recurringDays.contains(todayIsoWeekday) }) ?? appState.dienstplans.first {
                        TransitCard(accentColor: TransitColor.emerald) {
                            HStack {
                                TransitStatusPill(text: "Heute im Dienst", color: TransitColor.emerald, icon: "clock.badge.checkmark")
                                Spacer()
                                Text("\(todayPlan.routeIds.count) Fahrten")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                            }
                            Text(todayPlan.name)
                                .font(.title3.weight(.black))
                            if let firstId = todayPlan.routeIds.first,
                               let firstRoute = appState.routes.first(where: { $0.id == firstId }) {
                                HStack(spacing: 8) {
                                    TransitLineBadge(lineNumber: firstRoute.lineBadge, compact: true)
                                    Text(firstRoute.routeBodyName)
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                    Spacer()
                                    if let t = todayPlan.startTimes.first, !t.isEmpty {
                                        Text(t)
                                            .font(.subheadline.weight(.heavy))
                                            .monospacedDigit()
                                            .foregroundStyle(TransitColor.blue)
                                    }
                                }
                                Button {
                                    appState.startDriving(route: firstRoute, dienstplan: todayPlan, legIndex: 0)
                                } label: {
                                    Label("Dienst starten", systemImage: "play.fill")
                                        .font(.subheadline.bold())
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(TransitColor.emerald)
                            }
                        }
                    }

                    if appState.dienstplans.isEmpty {
                        TransitCard {
                            VStack(spacing: 10) {
                                Image(systemName: "calendar.badge.clock")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("Noch kein Dienstplan")
                                    .font(.headline)
                                Text("Erstelle deinen Schichtplan mit Abfahrtszeiten — er wird automatisch mit Android & iPhone synchronisiert.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        }
                    } else {
                        ForEach(appState.dienstplans) { plan in
                            dienstplanCard(plan)
                        }
                    }
                }
                .padding(16)
            }
            .background((scheme == .dark ? TransitColor.navy : TransitColor.bgLight).ignoresSafeArea())
            .navigationTitle("Dienstplan")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editingPlan = nil
                        showEditor = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showEditor) {
                DienstplanEditorSheet(initialPlan: editingPlan)
                    .environmentObject(appState)
            }
        }
    }

    private func dienstplanCard(_ plan: Dienstplan) -> some View {
        TransitCard(accentColor: TransitColor.blue) {
            HStack {
                Text(plan.name)
                    .font(.headline.bold())
                Spacer()
                Button {
                    editingPlan = plan
                    showEditor = true
                } label: {
                    Image(systemName: "pencil")
                }
                Button(role: .destructive) {
                    Task { await appState.deleteDienstplan(id: plan.id) }
                } label: {
                    Image(systemName: "trash")
                }
            }

            // Weekday pills
            HStack(spacing: 6) {
                ForEach(weekdayLabels, id: \.0) { day, label in
                    let active = plan.recurringDays.contains(day)
                    Text(label)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(active ? TransitColor.blue : Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(active ? .white : .secondary)
                }
            }

            // Leg timeline
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(plan.routeIds.enumerated()), id: \.offset) { idx, routeId in
                    let route = appState.routes.first { $0.id == routeId }
                    let timeStr = idx < plan.startTimes.count ? plan.startTimes[idx] : "--:--"
                    HStack(spacing: 10) {
                        Text(timeStr)
                            .font(.caption.weight(.black))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .leading)
                            .foregroundStyle(TransitColor.blue)
                        if let route {
                            TransitLineBadge(lineNumber: route.lineBadge, compact: true)
                            Text(route.routeBodyName)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Button {
                                appState.startDriving(route: route, dienstplan: plan, legIndex: idx)
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .foregroundStyle(TransitColor.emerald)
                            }
                        } else {
                            Text("Linie nicht gefunden")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct DienstplanEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let initialPlan: Dienstplan?
    @State private var name = ""
    @State private var recurringDays: Set<Int> = [1, 2, 3, 4, 5]
    @State private var selectedRouteIds: [String] = []
    @State private var startTimes: [String] = []

    private let weekdayLabels = [(1, "Mo"), (2, "Di"), (3, "Mi"), (4, "Do"), (5, "Fr"), (6, "Sa"), (7, "So")]

    var body: some View {
        NavigationStack {
            Form {
                Section("Schichtname") {
                    TextField("z. B. Frühdienst Werktag", text: $name)
                }
                Section("Wochentage") {
                    HStack {
                        ForEach(weekdayLabels, id: \.0) { day, label in
                            let on = recurringDays.contains(day)
                            Button(label) {
                                if on { recurringDays.remove(day) } else { recurringDays.insert(day) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(on ? TransitColor.blue : .gray.opacity(0.35))
                            .controlSize(.small)
                        }
                    }
                }
                Section("Ausgewählte Fahrten (\(selectedRouteIds.count))") {
                    ForEach(Array(selectedRouteIds.enumerated()), id: \.offset) { idx, rid in
                        let r = appState.routes.first { $0.id == rid }
                        HStack {
                            Text(r?.name ?? rid).lineLimit(1)
                            Spacer()
                            TextField("HH:mm", text: Binding(
                                get: { idx < startTimes.count ? startTimes[idx] : "08:00" },
                                set: { val in
                                    while startTimes.count <= idx { startTimes.append("08:00") }
                                    startTimes[idx] = val
                                }
                            ))
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                        }
                    }
                    .onDelete { offsets in
                        selectedRouteIds.remove(atOffsets: offsets)
                        for idx in offsets.reversed() where idx < startTimes.count {
                            startTimes.remove(at: idx)
                        }
                    }
                }
                Section("Linie hinzufügen") {
                    ForEach(appState.routes) { r in
                        Button {
                            selectedRouteIds.append(r.id)
                            startTimes.append("08:00")
                        } label: {
                            HStack {
                                TransitLineBadge(lineNumber: r.lineBadge, compact: true)
                                Text(r.routeBodyName).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(TransitColor.blue)
                            }
                        }
                    }
                }
            }
            .navigationTitle(initialPlan == nil ? "Neuer Dienstplan" : "Dienstplan bearbeiten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        Task { await save() }
                    }
                    .disabled(selectedRouteIds.isEmpty)
                }
            }
            .onAppear {
                if let p = initialPlan {
                    name = p.name
                    recurringDays = p.recurringDays
                    selectedRouteIds = p.routeIds
                    startTimes = p.startTimes
                }
            }
        }
    }

    private func save() async {
        let plan = Dienstplan(
            id: initialPlan?.id ?? UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Unbenannter Dienstplan" : name.trimmingCharacters(in: .whitespaces),
            routeIds: selectedRouteIds,
            recurringDays: recurringDays,
            startTimes: Array(startTimes.prefix(selectedRouteIds.count)),
            completedRuns: initialPlan?.completedRuns ?? [],
            createdAt: initialPlan?.createdAt ?? Int64(Date().timeIntervalSince1970 * 1000)
        )
        await appState.saveDienstplan(plan)
        dismiss()
    }
}
