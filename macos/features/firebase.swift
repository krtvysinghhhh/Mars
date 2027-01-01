import Foundation

/// Native Firebase Authentication (Google PKCE + GitHub Device Flow) and
/// Firestore REST transport for Mars (`marsbykrtvysingh`, Spark free tier).
struct FirebaseIdentity {
    static let base = URL(string: "https://marsbykrtvysingh.firebaseapp.com")!
    static let github = "Ov23li6Re45ZiOXd4MxK"
    static let current: Self? = {
        guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              values["PROJECT_ID"] as? String == "marsbykrtvysingh",
              values["BUNDLE_ID"] as? String == Bundle.main.bundleIdentifier,
              let key = values["API_KEY"] as? String,
              let client = values["CLIENT_ID"] as? String,
              let scheme = values["REVERSED_CLIENT_ID"] as? String
        else { return nil }
        return Self(key: key, client: client, scheme: scheme)
    }()

    let key, client, scheme: String
    var redirect: String { scheme + ":/oauthredirect" }

    enum Problem: Error { case denied, invalid, offline, expired, missing, quota }

    struct Login: Codable, Equatable {
        let uid: String
        let refresh: String
        let id: String
        let providerId: String
        let displayName: String?
        let email: String?
        let photoURL: String?
    }

    struct EncryptedEnvelope: Codable, Equatable {
        let recordId: String
        let category: String
        let ciphertext: String
        let nonce: String
        let tag: String
        let salt: String
        let schemaVersion: Int
        let revision: Int
        let deleted: Bool
        let deviceId: String
        let updatedAt: String?
    }

    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return fields.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }

    @MainActor func googleStart(state: String, verifier: String) -> URL? {
        URL(
            string: "https://accounts.google.com/o/oauth2/v2/auth?"
                + Self.form([
                    "client_id": client, "scope": "openid email profile", "response_type": "code",
                    "redirect_uri": redirect, "state": state, "code_challenge_method": "S256",
                    "code_challenge": RouterAuthorization.challenge(verifier), "prompt": "select_account",
                ]))
    }

    func googleCode(_ url: URL, state: String) throws -> String {
        guard url.absoluteString.components(separatedBy: "?").first == redirect, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).map({ $0.value }) == [state],
              !items.contains(where: { $0.name == "error" }),
              items.filter({ $0.name == "code" }).count == 1,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw Problem.denied }
        return code
    }

    private func send(
        _ address: String, fields: [String: String]? = nil, json: [String: Any]? = nil,
        bearer: String? = nil, method: String = "POST"
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let url = URL(string: address) else { throw Problem.invalid }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if url.host?.hasSuffix(".googleapis.com") == true {
            request.setValue("dev.mars.workspace", forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let fields {
            request.httpBody = Data(Self.form(fields).utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let transport = URLSession(
            configuration: config, delegate: AccountService.NoRedirect(), delegateQueue: nil)
        defer { transport.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw Problem.offline
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, data.count < 1_048_576 else {
            throw Problem.invalid
        }
        if http.statusCode == 404 { throw Problem.missing }
        if http.statusCode == 429 { throw Problem.quota }
        if http.statusCode == 403 { throw Problem.denied }
        if http.statusCode == 400 && url.host == "securetoken.googleapis.com" { throw Problem.expired }
        guard http.statusCode == 200,
              let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Problem.invalid }
        return result
    }

    func google(code: String, verifier: String) async throws -> Login {
        let response = try await send(
            "https://oauth2.googleapis.com/token",
            fields: [
                "code": code, "client_id": client, "code_verifier": verifier,
                "redirect_uri": redirect, "grant_type": "authorization_code",
            ])
        guard let id = response["id_token"] as? String else { throw Problem.invalid }
        return try await exchange(["id_token": id, "providerId": "google.com"])
    }

    /// Official GitHub Device Flow (public client ID only, no client secret, minimal identity scope).
    func githubLogin(show: @MainActor (String) -> Void) async throws -> Login {
        let response = try await send(
            "https://github.com/login/device/code",
            fields: ["client_id": Self.github, "scope": "read:user user:email"])
        guard let device = response["device_code"] as? String,
              let code = response["user_code"] as? String,
              response["verification_uri"] as? String == "https://github.com/login/device",
              let seconds = response["expires_in"] as? Int, (1...900).contains(seconds)
        else { throw Problem.invalid }
        var interval = max(5, min(60, response["interval"] as? Int ?? 5))
        let deadline = Date().addingTimeInterval(Double(seconds))
        await show(code)
        while Date().addingTimeInterval(Double(interval)) < deadline {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            let result = try await send(
                "https://github.com/login/oauth/access_token",
                fields: [
                    "client_id": Self.github, "device_code": device,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                ])
            switch result["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case nil:
                guard let token = result["access_token"] as? String else { throw Problem.invalid }
                return try await exchange(["access_token": token, "providerId": "github.com"])
            default: throw Problem.denied
            }
        }
        throw Problem.expired
    }

    private func exchange(_ fields: [String: String]) async throws -> Login {
        let result = try await send(
            "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=" + key,
            json: [
                "postBody": Self.form(fields),
                "requestUri": Self.base.absoluteString + "/__/auth/handler",
                "returnSecureToken": true,
            ])
        guard let uid = result["localId"] as? String,
              let id = result["idToken"] as? String,
              let refresh = result["refreshToken"] as? String,
              let providerId = result["providerId"] as? String,
              providerId == fields["providerId"]
        else { throw Problem.invalid }
        return Login(
            uid: uid,
            refresh: refresh,
            id: id,
            providerId: providerId,
            displayName: (result["displayName"] as? String) ?? (result["fullName"] as? String),
            email: result["email"] as? String,
            photoURL: result["photoUrl"] as? String
        )
    }

    /// Renew ID token from persistent Firebase refresh token and refresh profile metadata.
    func renew(_ token: String, fallbackProvider: String = "google.com") async throws -> Login {
        let result = try await send(
            "https://securetoken.googleapis.com/v1/token?key=" + key,
            fields: ["grant_type": "refresh_token", "refresh_token": token])
        guard let uid = result["user_id"] as? String,
              let id = result["id_token"] as? String,
              let refresh = result["refresh_token"] as? String
        else { throw Problem.invalid }
        var displayName: String?
        var email: String?
        var photoURL: String?
        var providerId = fallbackProvider
        if let lookup = try? await send(
            "https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=" + key,
            json: ["idToken": id]),
           let users = lookup["users"] as? [[String: Any]],
           let first = users.first {
            displayName = first["displayName"] as? String
            email = first["email"] as? String
            photoURL = first["photoUrl"] as? String
            if let info = (first["providerUserInfo"] as? [[String: Any]])?.first,
               let pid = info["providerId"] as? String {
                providerId = pid
            }
        }
        return Login(
            uid: uid,
            refresh: refresh,
            id: id,
            providerId: providerId,
            displayName: displayName,
            email: email,
            photoURL: photoURL
        )
    }

    /// Commit a client-side AES-256-GCM encrypted envelope to `users/{uid}/sync/{recordId}`.
    func commitEncryptedEnvelope(_ login: Login, envelope: EncryptedEnvelope) async throws {
        guard AccountService.opaque(login.uid, min: 1, max: 128),
              AccountService.opaque(envelope.recordId, min: 1, max: 128) else { throw Problem.invalid }
        let db = "projects/marsbykrtvysingh/databases/(default)/documents"
        let path = db + "/users/" + login.uid + "/sync/" + envelope.recordId
        let write: [String: Any] = [
            "update": [
                "name": path,
                "fields": [
                    "ciphertext": ["stringValue": envelope.ciphertext],
                    "nonce": ["stringValue": envelope.nonce],
                    "tag": ["stringValue": envelope.tag],
                    "salt": ["stringValue": envelope.salt],
                    "category": ["stringValue": envelope.category],
                    "schemaVersion": ["integerValue": String(envelope.schemaVersion)],
                    "revision": ["integerValue": String(envelope.revision)],
                    "deleted": ["booleanValue": envelope.deleted],
                    "deviceId": ["stringValue": envelope.deviceId],
                ],
            ],
            "updateTransforms": [["fieldPath": "updatedAt", "setToServerValue": "REQUEST_TIME"]],
        ]
        _ = try await send(
            "https://firestore.googleapis.com/v1/" + db + ":commit",
            json: ["writes": [write]],
            bearer: login.id
        )
    }

    /// Fetch encrypted envelopes for `uid` (bounded page size for Spark free-tier efficiency).
    func listEncryptedEnvelopes(_ login: Login, pageSize: Int = 50) async throws -> [EncryptedEnvelope] {
        guard AccountService.opaque(login.uid, min: 1, max: 128) else { throw Problem.invalid }
        let db = "projects/marsbykrtvysingh/databases/(default)/documents"
        let url = "https://firestore.googleapis.com/v1/\(db)/users/\(login.uid)/sync?pageSize=\(min(max(pageSize, 1), 100))"
        let result: [String: Any]
        do {
            result = try await send(url, bearer: login.id, method: "GET")
        } catch Problem.missing {
            return []
        }
        guard let docs = result["documents"] as? [[String: Any]] else { return [] }
        return docs.compactMap { doc in
            guard let name = doc["name"] as? String,
                  let recordId = name.split(separator: "/").last.map(String.init),
                  let f = doc["fields"] as? [String: [String: Any]],
                  let ciphertext = f["ciphertext"]?["stringValue"] as? String,
                  let nonce = f["nonce"]?["stringValue"] as? String,
                  let tag = f["tag"]?["stringValue"] as? String,
                  let salt = f["salt"]?["stringValue"] as? String,
                  let category = f["category"]?["stringValue"] as? String,
                  let schemaRaw = f["schemaVersion"]?["integerValue"] as? String,
                  let schemaVersion = Int(schemaRaw),
                  let revRaw = f["revision"]?["integerValue"] as? String,
                  let revision = Int(revRaw),
                  let deleted = f["deleted"]?["booleanValue"] as? Bool,
                  let deviceId = f["deviceId"]?["stringValue"] as? String
            else { return nil }
            let updatedAt = f["updatedAt"]?["timestampValue"] as? String
            return EncryptedEnvelope(
                recordId: recordId, category: category, ciphertext: ciphertext,
                nonce: nonce, tag: tag, salt: salt, schemaVersion: schemaVersion,
                revision: revision, deleted: deleted, deviceId: deviceId, updatedAt: updatedAt
            )
        }
    }
}
