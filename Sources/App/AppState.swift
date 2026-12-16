import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var isLoggedIn: Bool = false
    @Published var userProfile: UserProfile? = nil
    @Published var routes: [BusRoute] = []
    @Published var dienstplans: [Dienstplan] = []
    @Published var favoriteRouteIds: Set<String> = []
    @Published var lastUsedRouteId: String? = UserDefaults.standard.string(forKey: "last_used_route_id")

    @Published var activeDrivingRoute: BusRoute? = nil
    @Published var activeDienstplan: Dienstplan? = nil
    @Published var activeDienstplanLegIndex: Int = 0

    @Published var isSyncing: Bool = false
    @Published var syncBannerMessage: String? = nil

    private let firebase = FirebaseRestClient.shared
    private let repo = RouteRepository.shared

    func bootstrap() async {
        let logged = await firebase.isLoggedIn
        isLoggedIn = logged
        if logged {
            await hydrateAndSync(showRestoreBanner: true)
        }
    }

    func hydrateAndSync(showRestoreBanner: Bool = false) async {
        userProfile = await repo.fetchProfile()
        routes = await repo.loadLocalRoutes()
        dienstplans = await repo.loadLocalDienstplans()
        loadLocalFavorites()

        isSyncing = true
        let result = await repo.syncWithCloud()
        routes = await repo.loadLocalRoutes()
        dienstplans = await repo.loadLocalDienstplans()

        if let cloudFavs = await repo.fetchFavoritesFromCloud() {
            favoriteRouteIds.formUnion(cloudFavs)
            saveLocalFavorites()
        }
        isSyncing = false

        if showRestoreBanner && (result.downloadedRoutes > 0 || result.downloadedPlans > 0) {
            var parts: [String] = []
            if result.downloadedRoutes > 0 { parts.append("\(result.downloadedRoutes) Linien") }
            if result.downloadedPlans > 0 { parts.append("\(result.downloadedPlans) Dienstpläne") }
            syncBannerMessage = "\(parts.joined(separator: " & ")) aus deinem Konto wiederhergestellt"
            Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if syncBannerMessage != nil { syncBannerMessage = nil }
            }
        }
    }

    func onAuthSuccess() async {
        isLoggedIn = true
        await hydrateAndSync(showRestoreBanner: true)
    }

    func signOut() async {
        await firebase.clearSession()
        isLoggedIn = false
        userProfile = nil
        routes = []
        dienstplans = []
        favoriteRouteIds = []
        activeDrivingRoute = nil
        activeDienstplan = nil
    }

    func startDriving(route: BusRoute, dienstplan: Dienstplan? = nil, legIndex: Int = 0) {
        lastUsedRouteId = route.id
        UserDefaults.standard.set(route.id, forKey: "last_used_route_id")
        activeDienstplan = dienstplan
        activeDienstplanLegIndex = legIndex
        activeDrivingRoute = route
    }

    func stopDriving() {
        activeDrivingRoute = nil
        activeDienstplan = nil
    }

    func toggleFavorite(routeId: String) {
        if favoriteRouteIds.contains(routeId) {
            favoriteRouteIds.remove(routeId)
        } else {
            favoriteRouteIds.insert(routeId)
        }
        saveLocalFavorites()
        let snapshot = favoriteRouteIds
        Task { await repo.saveFavoritesToCloud(snapshot) }
    }

    func saveRoute(_ route: BusRoute) async {
        await repo.saveRoute(route, uploadToCloud: true)
        routes = await repo.loadLocalRoutes()
    }

    func deleteRoute(id: String) async {
        await repo.deleteRoute(id: id)
        favoriteRouteIds.remove(id)
        saveLocalFavorites()
        routes = await repo.loadLocalRoutes()
        await repo.saveFavoritesToCloud(favoriteRouteIds)
    }

    func saveDienstplan(_ plan: Dienstplan) async {
        await repo.saveDienstplan(plan, uploadToCloud: true)
        dienstplans = await repo.loadLocalDienstplans()
    }

    func deleteDienstplan(id: String) async {
        await repo.deleteDienstplan(id: id)
        dienstplans = await repo.loadLocalDienstplans()
    }

    private func loadLocalFavorites() {
        let arr = UserDefaults.standard.stringArray(forKey: "favorite_route_ids") ?? []
        favoriteRouteIds = Set(arr)
    }

    private func saveLocalFavorites() {
        UserDefaults.standard.set(Array(favoriteRouteIds), forKey: "favorite_route_ids")
    }
}
