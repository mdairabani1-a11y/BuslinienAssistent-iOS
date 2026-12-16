import SwiftUI

@main
struct BuslinienAssistentApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(appState)
                .environment(\.locale, Locale(identifier: "de_DE"))
                .task {
                    await appState.bootstrap()
                }
        }
    }
}

struct RootContainerView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            if !appState.isLoggedIn {
                AuthView()
            } else {
                TabView(selection: $selectedTab) {
                    HomeView()
                        .tabItem { Label("Linien", systemImage: "bus.fill") }
                        .tag(0)

                    DienstplanView()
                        .tabItem { Label("Dienstplan", systemImage: "calendar.badge.clock") }
                        .tag(1)

                    RecorderView()
                        .tabItem { Label("Aufnehmen", systemImage: "record.circle") }
                        .tag(2)

                    ProfileView()
                        .tabItem { Label("Profil", systemImage: "person.text.rectangle.fill") }
                        .tag(3)
                }
                .tint(TransitColor.blue)
                .fullScreenCover(item: $appState.activeDrivingRoute) { route in
                    DrivingScreen(route: route)
                        .environmentObject(appState)
                }
            }

            if let msg = appState.syncBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.icloud.fill")
                        .foregroundStyle(TransitColor.emerald)
                    Text(msg)
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(TransitColor.navy.opacity(0.95), in: Capsule())
                .shadow(radius: 8)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: appState.syncBannerMessage)
    }
}
