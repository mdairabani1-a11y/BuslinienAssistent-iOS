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

    // MARK: - OpenStreetMap Nominatim + Multi-Mirror Overpass Bus Line Import

    private static let overpassMirrors = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter"
    ]

    struct DiscoveredBusLine: Identifiable, Hashable, Sendable {
        let id: String
        let ref: String
        let sampleName: String
        let variantCount: Int
    }

    private func geocodeCityBBox(_ city: String) async -> (south: Double, west: Double, north: Double, east: Double)? {
        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "\(city), Deutschland"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("BuslinienAssistent-iOS/1.0 (contact: buslinien-assistent)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = arr.first,
              let bb = first["boundingbox"] as? [String], bb.count == 4,
              let s = Double(bb[0]), let n = Double(bb[1]),
              let w = Double(bb[2]), let e = Double(bb[3]) else {
            return nil
        }
        // Expand bbox slightly (~3 km) so regional bus lines starting/ending at the border are included
        let pad = 0.03
        return (s - pad, w - pad, n + pad, e + pad)
    }

    private func runOverpassQuery(_ query: String) async throws -> [String: Any] {
        var lastError: Error = NSError(domain: "Overpass", code: -1, userInfo: [NSLocalizedDescriptionKey: "Overpass-Server nicht erreichbar"])
        var formComps = URLComponents()
        formComps.queryItems = [URLQueryItem(name: "data", value: query)]
        let bodyData = (formComps.percentEncodedQuery ?? "").data(using: .utf8)

        for mirror in Self.overpassMirrors {
            guard let url = URL(string: mirror) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 35
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("BuslinienAssistent-iOS/1.0", forHTTPHeaderField: "User-Agent")
            req.httpBody = bodyData
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return root
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Discovers all bus line numbers available in a German city via Nominatim + Overpass.
    func discoverBusLinesInCity(_ city: String) async throws -> [DiscoveredBusLine] {
        let cleanCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCity.isEmpty else { return [] }

        let query: String
        if let bb = await geocodeCityBBox(cleanCity) {
            query = """
            [out:json][timeout:25];
            relation["route"="bus"]["ref"](\(bb.south),\(bb.west),\(bb.north),\(bb.east));
            out tags;
            """
        } else {
            let escaped = cleanCity.replacingOccurrences(of: "\"", with: "")
            query = """
            [out:json][timeout:25];
            area["name"~"\(escaped)",i]["boundary"="administrative"]->.a;
            relation["route"="bus"]["ref"](area.a);
            out tags;
            """
        }

        let root = try await runOverpassQuery(query)
        let elements = root["elements"] as? [[String: Any]] ?? []
        var grouped: [String: (name: String, count: Int)] = [:]
        for el in elements {
            guard let tags = el["tags"] as? [String: String],
                  let ref = tags["ref"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !ref.isEmpty else { continue }
            let from = tags["from"] ?? ""
            let to = tags["to"] ?? ""
            let label = (!from.isEmpty && !to.isEmpty) ? "\(from) → \(to)" : (tags["name"] ?? "Linie \(ref)")
            if let existing = grouped[ref] {
                grouped[ref] = (existing.name, existing.count + 1)
            } else {
                grouped[ref] = (label, 1)
            }
        }
        return grouped.map { ref, info in
            DiscoveredBusLine(id: ref, ref: ref, sampleName: info.name, variantCount: info.count)
        }.sorted { a, b in
            a.ref.localizedStandardCompare(b.ref) == .orderedAscending
        }
    }

    func importBusLineFromOSM(city: String, lineRef: String) async throws -> [BusRoute] {
        let cleanCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLine = lineRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCity.isEmpty, !cleanLine.isEmpty else { return [] }
        let safeLine = cleanLine.replacingOccurrences(of: "\"", with: "")

        let query: String
        if let bb = await geocodeCityBBox(cleanCity) {
            query = """
            [out:json][timeout:30];
            (
              relation["route"="bus"]["ref"~"^\(safeLine)$",i](\(bb.south),\(bb.west),\(bb.north),\(bb.east));
            )->.rels;
            .rels out body;
            .rels >;
            out body qt;
            """
        } else {
            let safeCity = cleanCity.replacingOccurrences(of: "\"", with: "")
            query = """
            [out:json][timeout:30];
            area["name"~"\(safeCity)",i]["boundary"="administrative"]->.searchArea;
            (
              relation["route"="bus"]["ref"~"^\(safeLine)$",i](area.searchArea);
            )->.rels;
            .rels out body;
            .rels >;
            out body qt;
            """
        }

        let root = try await runOverpassQuery(query)
        guard let elements = root["elements"] as? [[String: Any]] else { return [] }

        var nodes: [Int64: (lat: Double, lon: Double, name: String?, isSignal: Bool)] = [:]
        var ways: [Int64: (nodes: [Int64], street: String?, junction: String?, maxspeed: Int?)] = [:]
        var relations: [[String: Any]] = []

        for el in elements {
            let type = el["type"] as? String ?? ""
            let id = (el["id"] as? NSNumber)?.int64Value ?? 0
            let tags = el["tags"] as? [String: String] ?? [:]
            switch type {
            case "node":
                if let lat = el["lat"] as? Double, let lon = el["lon"] as? Double {
                    let isSig = tags["highway"] == "traffic_signals"
                    nodes[id] = (lat, lon, tags["name"], isSig)
                }
            case "way":
                let nds = (el["nodes"] as? [NSNumber])?.map(\.int64Value) ?? []
                let speed = Int((tags["maxspeed"] ?? "").components(separatedBy: CharacterSet.decimalDigits.inverted).joined())
                ways[id] = (nds, tags["name"], tags["junction"], speed)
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
            var orderedWaySegments: [(nodes: [Int64], street: String?, junction: String?, maxspeed: Int?)] = []

            for m in members {
                let mType = m["type"] as? String ?? ""
                let mRef = (m["ref"] as? NSNumber)?.int64Value ?? 0
                let role = m["role"] as? String ?? ""
                if mType == "node", role.contains("stop") || role.contains("platform"), let n = nodes[mRef] {
                    stopNodes.append((n.lat, n.lon, n.name ?? "Haltestelle"))
                } else if mType == "way", !role.contains("platform"), let w = ways[mRef], w.nodes.count >= 2 {
                    orderedWaySegments.append(w)
                }
            }

            // Stitch ways continuously head-to-tail (reversing backward OSM ways automatically)
            var points: [RoutePoint] = []
            var signals: [[Double]] = []
            var lastNodeId: Int64? = nil

            for (segIdx, seg) in orderedWaySegments.enumerated() {
                var nds = seg.nodes
                if let prev = lastNodeId {
                    if nds.last == prev && nds.first != prev {
                        nds.reverse()
                    }
                } else if segIdx + 1 < orderedWaySegments.count {
                    let nextSeg = orderedWaySegments[segIdx + 1].nodes
                    if (nds.first == nextSeg.first || nds.first == nextSeg.last) &&
                       !(nds.last == nextSeg.first || nds.last == nextSeg.last) {
                        nds.reverse()
                    }
                }
                lastNodeId = nds.last

                for nid in nds {
                    guard let n = nodes[nid] else { continue }
                    if n.isSignal {
                        let tooClose = signals.contains { s in
                            GeoMath.haversineMeters(lat1: s[0], lon1: s[1], lat2: n.lat, lon2: n.lon) <= 35.0
                        }
                        if !tooClose { signals.append([n.lat, n.lon]) }
                    }
                    if let last = points.last, last.latitude == n.lat && last.longitude == n.lon { continue }
                    points.append(RoutePoint(
                        latitude: n.lat,
                        longitude: n.lon,
                        junctionType: seg.junction,
                        streetName: seg.street,
                        maxSpeedKmh: seg.maxspeed
                    ))
                }
            }

            // Attach nearest OSM stops to route points
            for stop in stopNodes {
                var bestIdx = -1
                var bestDist = 60.0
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
                points: points,
                trafficSignals: signals
            )
            await saveRoute(route, uploadToCloud: true)
            imported.append(route)
        }
        return imported
    }
}
