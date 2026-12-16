import Foundation

/// Local + Cloud bidirectional repository for routes, Dienstplans, favorites, profiles, reports, and OSM import.
actor RouteRepository {
    static let shared = RouteRepository()
    private let firebase = FirebaseRestClient.shared
    private let fm = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private func baseDir(sub: String, owner: String) -> URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("\(sub)/\(owner)", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func ownerId() async -> String {
        await firebase.uid ?? "local"
    }

    // MARK: - Routes Local + Cloud

    func loadLocalRoutes() async -> [BusRoute] {
        let dir = baseDir(sub: "routes", owner: await ownerId())
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> BusRoute? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(BusRoute.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func saveRoute(_ route: BusRoute, uploadToCloud: Bool = true) async {
        let owner = await ownerId()
        let file = baseDir(sub: "routes", owner: owner).appendingPathComponent("route_\(route.id).json")
        if let data = try? encoder.encode(route) {
            try? data.write(to: file, options: .atomic)
        }
        if uploadToCloud, let uid = await firebase.uid {
            await uploadRouteToCloud(route, uid: uid)
        }
    }

    func deleteRoute(id: String) async {
        let owner = await ownerId()
        let file = baseDir(sub: "routes", owner: owner).appendingPathComponent("route_\(id).json")
        try? fm.removeItem(at: file)
        if let uid = await firebase.uid {
            try? await firebase.firestoreDelete(path: "users/\(uid)/routesV2/\(id)")
        }
    }

    private func uploadRouteToCloud(_ route: BusRoute, uid: String) async {
        guard let gz = CloudSyncCodec.encodeRouteCompacted(route) else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fields: [String: Any] = [
            "id": ["stringValue": route.id],
            "name": ["stringValue": route.name],
            "createdAt": ["integerValue": "\(route.createdAt)"],
            "updatedAt": ["integerValue": "\(nowMs)"],
            "jsonGzip": ["stringValue": gz]
        ]
        try? await firebase.firestorePatch(path: "users/\(uid)/routesV2/\(route.id)", fields: fields)
    }

    // MARK: - Dienstplans Local + Cloud

    func loadLocalDienstplans() async -> [Dienstplan] {
        let dir = baseDir(sub: "dienstplans", owner: await ownerId())
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> Dienstplan? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(Dienstplan.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func saveDienstplan(_ plan: Dienstplan, uploadToCloud: Bool = true) async {
        let owner = await ownerId()
        let file = baseDir(sub: "dienstplans", owner: owner).appendingPathComponent("dienstplan_\(plan.id).json")
        if let data = try? encoder.encode(plan) {
            try? data.write(to: file, options: .atomic)
        }
        if uploadToCloud, let uid = await firebase.uid {
            await uploadDienstplanToCloud(plan, uid: uid)
        }
    }

    func deleteDienstplan(id: String) async {
        let owner = await ownerId()
        let file = baseDir(sub: "dienstplans", owner: owner).appendingPathComponent("dienstplan_\(id).json")
        try? fm.removeItem(at: file)
        if let uid = await firebase.uid {
            try? await firebase.firestoreDelete(path: "users/\(uid)/dienstplans/\(id)")
        }
    }

    private func uploadDienstplanToCloud(_ plan: Dienstplan, uid: String) async {
        guard let gz = CloudSyncCodec.encode(plan) else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fields: [String: Any] = [
            "id": ["stringValue": plan.id],
            "name": ["stringValue": plan.name],
            "createdAt": ["integerValue": "\(plan.createdAt)"],
            "updatedAt": ["integerValue": "\(nowMs)"],
            "jsonGzip": ["stringValue": gz]
        ]
        try? await firebase.firestorePatch(path: "users/\(uid)/dienstplans/\(plan.id)", fields: fields)
    }

    // MARK: - Bidirectional Cloud Sync

    func syncWithCloud() async -> CloudSyncResult {
        guard let uid = await firebase.uid else {
            return CloudSyncResult(error: "Nicht angemeldet")
        }
        var result = CloudSyncResult()
        do {
            // 1. Routes bidirectional sync
            let localRoutes = Dictionary(uniqueKeysWithValues: (await loadLocalRoutes()).map { ($0.id, $0) })
            let cloudRouteDocs = try await firebase.firestoreListAll(path: "users/\(uid)/routesV2")
            var cloudRouteIds = Set<String>()

            for doc in cloudRouteDocs {
                guard let fields = doc["fields"] as? [String: Any] else { continue }
                let gz = (fields["jsonGzip"] as? [String: Any])?["stringValue"] as? String
                let legacy = (fields["json"] as? [String: Any])?["stringValue"] as? String
                guard let remote = CloudSyncCodec.decode(BusRoute.self, jsonGzip: gz, legacyJson: legacy) else { continue }
                cloudRouteIds.insert(remote.id)
                if let local = localRoutes[remote.id] {
                    if remote.createdAt > local.createdAt {
                        await saveRoute(remote, uploadToCloud: false)
                        result.downloadedRoutes += 1
                    }
                } else {
                    await saveRoute(remote, uploadToCloud: false)
                    result.downloadedRoutes += 1
                }
            }
            for (id, local) in localRoutes where !cloudRouteIds.contains(id) {
                await uploadRouteToCloud(local, uid: uid)
                result.uploadedRoutes += 1
            }

            // 2. Dienstplans bidirectional sync
            let localPlans = Dictionary(uniqueKeysWithValues: (await loadLocalDienstplans()).map { ($0.id, $0) })
            let cloudPlanDocs = (try? await firebase.firestoreListAll(path: "users/\(uid)/dienstplans")) ?? []
            var cloudPlanIds = Set<String>()

            for doc in cloudPlanDocs {
                guard let fields = doc["fields"] as? [String: Any] else { continue }
                let gz = (fields["jsonGzip"] as? [String: Any])?["stringValue"] as? String
                let legacy = (fields["json"] as? [String: Any])?["stringValue"] as? String
                guard let remote = CloudSyncCodec.decode(Dienstplan.self, jsonGzip: gz, legacyJson: legacy) else { continue }
                cloudPlanIds.insert(remote.id)
                if localPlans[remote.id] == nil {
                    await saveDienstplan(remote, uploadToCloud: false)
                    result.downloadedPlans += 1
                }
            }
            for (id, local) in localPlans where !cloudPlanIds.contains(id) {
                await uploadDienstplanToCloud(local, uid: uid)
                result.uploadedPlans += 1
            }
        } catch {
            result.error = error.localizedDescription
        }
        return result
    }

    // MARK: - Favorites Cloud Sync

    func fetchFavoritesFromCloud() async -> Set<String>? {
        guard let uid = await firebase.uid,
              let doc = try? await firebase.firestoreGet(path: "users/\(uid)"),
              let fields = doc["fields"] as? [String: Any],
              let favObj = fields["favoriteRouteIds"] as? [String: Any],
              let arrObj = favObj["arrayValue"] as? [String: Any],
              let values = arrObj["values"] as? [[String: Any]] else {
            return nil
        }
        return Set(values.compactMap { $0["stringValue"] as? String })
    }

    func saveFavoritesToCloud(_ ids: Set<String>) async {
        guard let uid = await firebase.uid else { return }
        let values = ids.sorted().map { ["stringValue": $0] }
        let fields: [String: Any] = [
            "favoriteRouteIds": ["arrayValue": ["values": values]]
        ]
        try? await firebase.firestorePatch(path: "users/\(uid)", fields: fields, updateMask: ["favoriteRouteIds"])
    }

    // MARK: - Profile & Problem Reports

    func fetchProfile() async -> UserProfile? {
        guard let uid = await firebase.uid else { return nil }
        let email = await firebase.email ?? ""
        let name = await firebase.displayName ?? ""
        let doc = try? await firebase.firestoreGet(path: "users/\(uid)")
        let fields = doc?["fields"] as? [String: Any]
        return UserProfile(
            uid: uid,
            displayName: (fields?["displayName"] as? [String: Any])?["stringValue"] as? String ?? name,
            email: (fields?["email"] as? [String: Any])?["stringValue"] as? String ?? email,
            planStatus: (fields?["planStatus"] as? [String: Any])?["stringValue"] as? String ?? "trial",
            admin: (fields?["admin"] as? [String: Any])?["booleanValue"] as? Bool ?? false
        )
    }

    func submitProblemReport(_ report: ProblemReport) async -> Bool {
        var fields: [String: Any] = [
            "id": ["stringValue": report.id],
            "userId": ["stringValue": report.userId],
            "userEmail": ["stringValue": report.userEmail],
            "routeId": ["stringValue": report.routeId],
            "routeName": ["stringValue": report.routeName],
            "type": ["stringValue": report.type],
            "description": ["stringValue": report.description],
            "guidancePhase": ["stringValue": report.guidancePhase],
            "status": ["stringValue": report.status],
            "adminReply": ["stringValue": report.adminReply],
            "createdAt": ["integerValue": "\(report.createdAt)"],
            "updatedAt": ["integerValue": "\(report.updatedAt)"]
        ]
        if let lat = report.latitude { fields["latitude"] = ["doubleValue": lat] }
        if let lon = report.longitude { fields["longitude"] = ["doubleValue": lon] }
        do {
            try await firebase.firestorePatch(path: "problemReports/\(report.id)", fields: fields)
            return true
        } catch {
            return false
        }
    }

    func fetchProblemReports(onlyMine: Bool) async -> [ProblemReport] {
        guard let uid = await firebase.uid,
              let docs = try? await firebase.firestoreListAll(path: "problemReports") else {
            return []
        }
        return docs.compactMap { doc -> ProblemReport? in
            guard let f = doc["fields"] as? [String: Any] else { return nil }
            let userId = (f["userId"] as? [String: Any])?["stringValue"] as? String ?? ""
            if onlyMine && userId != uid { return nil }
            let docId = (doc["name"] as? String)?.split(separator: "/").last.map(String.init) ?? UUID().uuidString
            return ProblemReport(
                id: (f["id"] as? [String: Any])?["stringValue"] as? String ?? docId,
                userId: userId,
                userEmail: (f["userEmail"] as? [String: Any])?["stringValue"] as? String ?? "",
                routeId: (f["routeId"] as? [String: Any])?["stringValue"] as? String ?? "",
                routeName: (f["routeName"] as? [String: Any])?["stringValue"] as? String ?? "",
                type: (f["type"] as? [String: Any])?["stringValue"] as? String ?? "Hinweis",
                description: (f["description"] as? [String: Any])?["stringValue"] as? String ?? "",
                latitude: (f["latitude"] as? [String: Any])?["doubleValue"] as? Double,
                longitude: (f["longitude"] as? [String: Any])?["doubleValue"] as? Double,
                status: (f["status"] as? [String: Any])?["stringValue"] as? String ?? "offen",
                adminReply: (f["adminReply"] as? [String: Any])?["stringValue"] as? String ?? "",
                createdAt: Int64((f["createdAt"] as? [String: Any])?["integerValue"] as? String ?? "") ?? 0,
                updatedAt: Int64((f["updatedAt"] as? [String: Any])?["integerValue"] as? String ?? "") ?? 0
            )
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func updateReportStatus(report: ProblemReport, status: String, adminReply: String) async -> Bool {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fields: [String: Any] = [
            "status": ["stringValue": status],
            "adminReply": ["stringValue": adminReply],
            "updatedAt": ["integerValue": "\(nowMs)"]
        ]
        do {
            try await firebase.firestorePatch(
                path: "problemReports/\(report.id)",
                fields: fields,
                updateMask: ["status", "adminReply", "updatedAt"]
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - OpenStreetMap Overpass Bus Line Import

    func importBusLineFromOSM(city: String, lineRef: String) async throws -> [BusRoute] {
        let cleanCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLine = lineRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCity.isEmpty, !cleanLine.isEmpty else { return [] }

        let query = """
        [out:json][timeout:30];
        area["name"~"\(cleanCity)",i]["boundary"="administrative"]->.searchArea;
        (
          relation["route"="bus"]["ref"="\(cleanLine)"](area.searchArea);
        );
        out body;
        >;
        out skel qt;
        """
        var req = URLRequest(url: URL(string: "https://overpass-api.de/api/interpreter")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 35
        req.httpBody = "data=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")".data(using: .utf8)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return [] }

        var nodes: [Int64: (lat: Double, lon: Double, name: String?)] = [:]
        var ways: [Int64: (nodes: [Int64], street: String?, junction: String?)] = [:]
        var relations: [[String: Any]] = []

        for el in elements {
            let type = el["type"] as? String ?? ""
            let id = (el["id"] as? NSNumber)?.int64Value ?? 0
            let tags = el["tags"] as? [String: String] ?? [:]
            switch type {
            case "node":
                if let lat = el["lat"] as? Double, let lon = el["lon"] as? Double {
                    nodes[id] = (lat, lon, tags["name"])
                }
            case "way":
                let nds = (el["nodes"] as? [NSNumber])?.map(\.int64Value) ?? []
                ways[id] = (nds, tags["name"], tags["junction"])
            case "relation":
                relations.append(el)
            default: break
            }
        }

        var imported: [BusRoute] = []
        for rel in relations {
            let tags = rel["tags"] as? [String: String] ?? [:]
            let relId = (rel["id"] as? NSNumber)?.int64Value ?? Int64.random(in: 1...999999)
            let from = tags["from"] ?? ""
            let to = tags["to"] ?? ""
            let title = (!from.isEmpty && !to.isEmpty)
                ? "Linie \(cleanLine): \(from) → \(to)"
                : (tags["name"] ?? "Linie \(cleanLine) (\(cleanCity))")

            let members = rel["members"] as? [[String: Any]] ?? []
            var stopNodes: [(lat: Double, lon: Double, name: String)] = []
            var points: [RoutePoint] = []

            for m in members {
                let mType = m["type"] as? String ?? ""
                let mRef = (m["ref"] as? NSNumber)?.int64Value ?? 0
                let role = m["role"] as? String ?? ""
                if mType == "node", role.contains("stop") || role.contains("platform"), let n = nodes[mRef] {
                    stopNodes.append((n.lat, n.lon, n.name ?? "Haltestelle"))
                } else if mType == "way", let w = ways[mRef] {
                    for nid in w.nodes {
                        guard let n = nodes[nid] else { continue }
                        if let last = points.last, last.latitude == n.lat && last.longitude == n.lon { continue }
                        points.append(RoutePoint(
                            latitude: n.lat,
                            longitude: n.lon,
                            junctionType: w.junction,
                            streetName: w.street
                        ))
                    }
                }
            }

            // Attach nearest OSM stops to route points
            for stop in stopNodes {
                var bestIdx = -1
                var bestDist = 45.0
                for i in points.indices {
                    let d = GeoMath.haversineMeters(lat1: stop.lat, lon1: stop.lon, lat2: points[i].latitude, lon2: points[i].longitude)
                    if d < bestDist { bestDist = d; bestIdx = i }
                }
                if bestIdx >= 0 {
                    points[bestIdx].isBusStop = true
                    points[bestIdx].busStopName = stop.name
                }
            }

            guard points.count >= 5 else { continue }
            let route = BusRoute(
                id: "osm_\(relId)",
                name: title,
                description: "OpenStreetMap Import\nStadt: \(cleanCity.uppercased())",
                points: points
            )
            await saveRoute(route, uploadToCloud: true)
            imported.append(route)
        }
        return imported
    }
}
