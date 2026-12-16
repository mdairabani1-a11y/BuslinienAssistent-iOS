import Foundation

enum FirebaseError: LocalizedError {
    case notAuthenticated
    case httpError(code: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "Nicht angemeldet."
        case .httpError(_, let message): return message
        case .invalidResponse: return "Ungültige Serverantwort."
        }
    }
}

/// Direct Firebase Auth + Firestore REST client matching Android's `FirebaseRest.kt`.
actor FirebaseRestClient {
    static let shared = FirebaseRestClient()

    static let apiKey = "AIzaSyCFi9Y-hcTVn3bwb6uhVIUry4BlhCJnsVY"
    static let projectId = "test1-9ed1e"
    static let firestoreBase = "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents"
    static let identityBase = "https://identitytoolkit.googleapis.com/v1"

    private let defaults = UserDefaults.standard
    private let session: URLSession
    private var sessionGeneration: Int64 = 0

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: config)
    }

    var uid: String? { defaults.string(forKey: "fb_uid") }
    var email: String? { defaults.string(forKey: "fb_email") }
    var displayName: String? { defaults.string(forKey: "fb_displayName") }
    var isLoggedIn: Bool { defaults.string(forKey: "fb_refreshToken") != nil && uid != nil }

    private func saveSession(uid: String, email: String?, displayName: String?, idToken: String, refreshToken: String, expiresIn: Double) {
        defaults.set(uid, forKey: "fb_uid")
        defaults.set(email, forKey: "fb_email")
        if let displayName, !displayName.isEmpty {
            defaults.set(displayName, forKey: "fb_displayName")
        }
        defaults.set(idToken, forKey: "fb_idToken")
        defaults.set(refreshToken, forKey: "fb_refreshToken")
        defaults.set(Date().timeIntervalSince1970 + max(60, expiresIn - 60), forKey: "fb_expiresAt")
    }

    func clearSession() {
        sessionGeneration += 1
        ["fb_uid", "fb_email", "fb_displayName", "fb_idToken", "fb_refreshToken", "fb_expiresAt"].forEach {
            defaults.removeObject(forKey: $0)
        }
    }

    func validIdToken(forceRefresh: Bool = false) async throws -> String {
        let gen = sessionGeneration
        if !forceRefresh,
           let token = defaults.string(forKey: "fb_idToken"),
           Date().timeIntervalSince1970 < defaults.double(forKey: "fb_expiresAt") {
            return token
        }
        guard let refreshToken = defaults.string(forKey: "fb_refreshToken") else {
            throw FirebaseError.notAuthenticated
        }
        let encoded = refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? refreshToken
        var req = URLRequest(url: URL(string: "https://securetoken.googleapis.com/v1/token?key=\(Self.apiKey)")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "grant_type=refresh_token&refresh_token=\(encoded)".data(using: .utf8)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = json["id_token"] as? String else {
            throw FirebaseError.notAuthenticated
        }
        guard sessionGeneration == gen else { throw FirebaseError.notAuthenticated }
        let expiresIn = Double(json["expires_in"] as? String ?? "3600") ?? 3600
        let nextRefresh = json["refresh_token"] as? String ?? refreshToken
        defaults.set(newToken, forKey: "fb_idToken")
        defaults.set(nextRefresh, forKey: "fb_refreshToken")
        defaults.set(Date().timeIntervalSince1970 + max(60, expiresIn - 60), forKey: "fb_expiresAt")
        return newToken
    }

    // MARK: - Auth

    func signIn(email: String, password: String) async throws {
        let payload: [String: Any] = ["email": email, "password": password, "returnSecureToken": true]
        let r = try await postJson(url: "\(Self.identityBase)/accounts:signInWithPassword?key=\(Self.apiKey)", body: payload)
        guard let localId = r["localId"] as? String,
              let idToken = r["idToken"] as? String,
              let refreshToken = r["refreshToken"] as? String else {
            throw FirebaseError.invalidResponse
        }
        let exp = Double(r["expiresIn"] as? String ?? "3600") ?? 3600
        saveSession(uid: localId, email: r["email"] as? String ?? email, displayName: r["displayName"] as? String, idToken: idToken, refreshToken: refreshToken, expiresIn: exp)
    }

    func signUp(name: String, email: String, password: String) async throws {
        let payload: [String: Any] = ["email": email, "password": password, "returnSecureToken": true]
        let r = try await postJson(url: "\(Self.identityBase)/accounts:signUp?key=\(Self.apiKey)", body: payload)
        guard let localId = r["localId"] as? String,
              let idToken = r["idToken"] as? String,
              let refreshToken = r["refreshToken"] as? String else {
            throw FirebaseError.invalidResponse
        }
        let exp = Double(r["expiresIn"] as? String ?? "3600") ?? 3600
        saveSession(uid: localId, email: r["email"] as? String ?? email, displayName: name, idToken: idToken, refreshToken: refreshToken, expiresIn: exp)
        if !name.isEmpty {
            try? await updateDisplayName(name)
        }
    }

    func sendPasswordReset(email: String) async throws {
        let payload: [String: Any] = ["requestType": "PASSWORD_RESET", "email": email]
        _ = try await postJson(url: "\(Self.identityBase)/accounts:sendOobCode?key=\(Self.apiKey)", body: payload)
    }

    func updateDisplayName(_ name: String) async throws {
        let token = try await validIdToken()
        let payload: [String: Any] = ["idToken": token, "displayName": name, "returnSecureToken": false]
        _ = try await postJson(url: "\(Self.identityBase)/accounts:update?key=\(Self.apiKey)", body: payload)
        defaults.set(name, forKey: "fb_displayName")
    }

    func changePassword(currentPassword: String, newPassword: String) async throws {
        guard let mail = email else { throw FirebaseError.notAuthenticated }
        try await signIn(email: mail, password: currentPassword)
        let token = try await validIdToken()
        let payload: [String: Any] = ["idToken": token, "password": newPassword, "returnSecureToken": true]
        let r = try await postJson(url: "\(Self.identityBase)/accounts:update?key=\(Self.apiKey)", body: payload)
        if let newId = r["idToken"] as? String, let newRef = r["refreshToken"] as? String {
            let exp = Double(r["expiresIn"] as? String ?? "3600") ?? 3600
            defaults.set(newId, forKey: "fb_idToken")
            defaults.set(newRef, forKey: "fb_refreshToken")
            defaults.set(Date().timeIntervalSince1970 + max(60, exp - 60), forKey: "fb_expiresAt")
        }
    }

    func deleteAccount() async throws {
        let token = try await validIdToken()
        _ = try await postJson(url: "\(Self.identityBase)/accounts:delete?key=\(Self.apiKey)", body: ["idToken": token])
        clearSession()
    }

    // MARK: - Firestore REST

    func firestoreGet(path: String) async throws -> [String: Any]? {
        do {
            return try await authedRequest(method: "GET", url: "\(Self.firestoreBase)/\(path)", body: nil)
        } catch FirebaseError.httpError(let code, _) where code == 404 {
            return nil
        }
    }

    func firestoreListAll(path: String, pageSize: Int = 100) async throws -> [[String: Any]] {
        var allDocs: [[String: Any]] = []
        var pageToken: String? = nil
        var seenTokens = Set<String>()

        for _ in 0..<50 {
            var url = "\(Self.firestoreBase)/\(path)?pageSize=\(pageSize)"
            if let pt = pageToken, let enc = pt.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                url += "&pageToken=\(enc)"
            }
            let r = try await authedRequest(method: "GET", url: url, body: nil)
            if let docs = r["documents"] as? [[String: Any]] {
                allDocs.append(contentsOf: docs)
            }
            guard let next = r["nextPageToken"] as? String, !next.isEmpty, !seenTokens.contains(next) else {
                break
            }
            seenTokens.insert(next)
            pageToken = next
        }
        return allDocs
    }

    func firestorePatch(path: String, fields: [String: Any], updateMask: [String]? = nil) async throws {
        var url = "\(Self.firestoreBase)/\(path)"
        if let mask = updateMask, !mask.isEmpty {
            let q = mask.compactMap { f -> String? in
                guard let enc = f.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
                return "updateMask.fieldPaths=\(enc)"
            }.joined(separator: "&")
            url += "?\(q)"
        }
        _ = try await authedRequest(method: "PATCH", url: url, body: ["fields": fields])
    }

    func firestoreDelete(path: String) async throws {
        do {
            _ = try await authedRequest(method: "DELETE", url: "\(Self.firestoreBase)/\(path)", body: nil)
        } catch FirebaseError.httpError(let code, _) where code == 404 {
            return
        }
    }

    // MARK: - HTTP helpers

    private func authedRequest(method: String, url: String, body: [String: Any]?, retried: Bool = false) async throws -> [String: Any] {
        let token = try await validIdToken(forceRefresh: retried)
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FirebaseError.invalidResponse }
        if http.statusCode == 401 && !retried {
            return try await authedRequest(method: method, url: url, body: body, retried: true)
        }
        if !(200...299).contains(http.statusCode) {
            let msg = parseErrorMessage(data: data, status: http.statusCode)
            throw FirebaseError.httpError(code: http.statusCode, message: msg)
        }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func postJson(url: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FirebaseError.invalidResponse }
        if !(200...299).contains(http.statusCode) {
            throw FirebaseError.httpError(code: http.statusCode, message: parseErrorMessage(data: data, status: http.statusCode))
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func parseErrorMessage(data: Data, status: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any],
           let raw = err["message"] as? String {
            switch raw {
            case "EMAIL_NOT_FOUND", "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD":
                return "E-Mail oder Passwort ist falsch."
            case "EMAIL_EXISTS":
                return "Diese E-Mail-Adresse ist bereits registriert."
            case "WEAK_PASSWORD":
                return "Das Passwort muss mindestens 6 Zeichen lang sein."
            case "TOO_MANY_ATTEMPTS_TRY_LATER":
                return "Zu viele Versuche. Bitte später erneut versuchen."
            default:
                return raw
            }
        }
        return "Serverfehler (\(status))"
    }
}
