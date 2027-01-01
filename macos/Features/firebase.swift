import Foundation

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
      let key = values["API_KEY"] as? String, let client = values["CLIENT_ID"] as? String,
      let scheme = values["REVERSED_CLIENT_ID"] as? String
    else { return nil }
    return Self(key: key, client: client, scheme: scheme)
  }()
  let key, client, scheme: String
  var redirect: String { scheme + ":/oauthredirect" }
  enum Problem: Error { case denied, invalid, offline, expired, missing }
  struct Login {
    let uid, refresh, id: String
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
    let (data, response) = try await transport.data(for: request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, data.count < 262144 else {
      throw Problem.invalid
    }
    if http.statusCode == 404 { throw Problem.missing }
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
  func githubLogin(show: @MainActor (String) -> Void) async throws -> Login {
    let response = try await send(
      "https://github.com/login/device/code", fields: ["client_id": Self.github])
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
        "postBody": Self.form(fields), "requestUri": Self.base.absoluteString + "/__/auth/handler",
        "returnSecureToken": true,
      ])
    guard let uid = result["localId"] as? String, let id = result["idToken"] as? String,
      let refresh = result["refreshToken"] as? String,
      result["providerId"] as? String == fields["providerId"]
    else { throw Problem.invalid }
    return Login(uid: uid, refresh: refresh, id: id)
  }
  func renew(_ token: String) async throws -> Login {
    let result = try await send(
      "https://securetoken.googleapis.com/v1/token?key=" + key,
      fields: ["grant_type": "refresh_token", "refresh_token": token])
    guard let uid = result["user_id"] as? String, let id = result["id_token"] as? String,
      let refresh = result["refresh_token"] as? String
    else { throw Problem.invalid }
    return Login(uid: uid, refresh: refresh, id: id)
  }
  func appearance(_ login: Login, save: TextSize?) async throws -> TextSize {
    guard AccountService.opaque(login.uid, min: 1, max: 128) else { throw Problem.invalid }
    let db = "projects/marsbykrtvysingh/databases/(default)/documents"
    let path = db + "/users/" + login.uid + "/preferences/appearance"
    let root = "https://firestore.googleapis.com/v1/"
    if let save {
      let write: [String: Any] = [
        "update": ["name": path, "fields": ["textSize": ["stringValue": save.rawValue]]],
        "updateTransforms": [["fieldPath": "updatedAt", "setToServerValue": "REQUEST_TIME"]],
      ]
      _ = try await send(root + db + ":commit", json: ["writes": [write]], bearer: login.id)
      return save
    }
    let result = try await send(root + path, bearer: login.id, method: "GET")
    guard let fields = result["fields"] as? [String: Any],
      let size = fields["textSize"] as? [String: String],
      let raw = size["stringValue"], let value = TextSize(rawValue: raw)
    else { throw Problem.invalid }
    return value
  }
}
