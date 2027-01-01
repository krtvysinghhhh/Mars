import Foundation

/// Original Mars iOS Companion API client targeting the Mars Host v1 protocol
/// (pairing, scoped project/thread lists, idempotent runs, event replay, approvals, cancellation).
public final class MarsCompanionClient: Sendable {
    public let baseURL: URL
    public let token: String?

    public init(baseURL: URL, token: String? = nil) {
        self.baseURL = baseURL
        self.token = token
    }

    public func request(path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> (Int, Data) {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("1", forHTTPHeaderField: "X-Mars-Protocol")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (code, data)
    }

    public func pair(code: String, role: String = "operator", deviceId: String) async throws -> (Int, Data) {
        try await request(
            path: "/pair",
            method: "POST",
            body: ["code": code, "role": role, "thumbprint": deviceId, "jti": UUID().uuidString]
        )
    }

    public func startRun(requestId: String, projectId: String, sessionId: String, prompt: String) async throws -> (Int, Data) {
        try await request(
            path: "/v1/host/runs",
            method: "POST",
            body: ["request_id": requestId, "project_id": projectId, "session_id": sessionId, "prompt": prompt]
        )
    }

    public func answerApproval(requestId: String, callId: String, allow: Bool) async throws -> (Int, Data) {
        try await request(
            path: "/v1/host/approvals",
            method: "POST",
            body: ["request_id": requestId, "call_id": callId, "allow": allow]
        )
    }

    public func cancelRun(requestId: String) async throws -> (Int, Data) {
        try await request(path: "/v1/host/cancel", method: "POST", body: ["request_id": requestId])
    }
}
