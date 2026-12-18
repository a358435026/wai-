#if !SUISHENG_EMBEDDED
import Foundation
import Security

struct VelaFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

enum VelaCredentials {
    static func query(_ address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.vela.voice.session",
         kSecAttrAccount as String: address]
    }
    static func load(_ address: String) -> String {
        var q = query(address)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    static func save(_ token: String, address: String) throws {
        var q = query(address)
        let status: OSStatus
        if token.isEmpty {
            status = SecItemDelete(q as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let values: [String: Any] = [
                kSecValueData as String: Data(token.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let result = SecItemUpdate(q as CFDictionary, values as CFDictionary)
            if result == errSecItemNotFound {
                q.merge(values) { _, value in value }
                status = SecItemAdd(q as CFDictionary, nil)
            } else { status = result }
        }
        guard status == errSecSuccess else { throw KeychainStore.StoreError.status(status) }
    }
}

// Never follow an HTTP redirect with a credential. Bind each code to its configured origin.
private final class VelaNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct VelaPacket: Decodable {
    let type: String
    var id: Int?
    var seq: Int?
    var text: String?
    var lang: String?
    var pcm: String?
    var message: String?
    var demo: Bool?
}

@MainActor
final class VelaGateway {
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var cancelled = false
    private struct Ticket: Decodable { let ticket: String }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: VelaNoRedirect(), delegateQueue: nil)
    }

    static func endpoint(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath == "" || parts.percentEncodedPath == "/",
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost","127.0.0.1"].contains(host)),
              let url = parts.url else { throw VelaFailure("请填写 Vela 服务的 HTTPS 地址，不含路径或登录信息。") }
        return url
    }

    func open(address: String, access: String, role: VelaRole,
              partner: String, locked: Bool, instructions: String) async throws {
        let base = try Self.endpoint(address)
        guard access.count >= 32, !access.hasPrefix("sk-"),
              !access.contains(where: \.isWhitespace) else {
            throw VelaFailure("请填入 Vela 服务访问码。模型密钥仅在服务器配置。")
        }
        var auth = URLRequest(url: base.appendingPathComponent("session"))
        auth.httpMethod = "POST"
        auth.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        auth.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["role":role.rawValue, "partner":partner, "locked":locked]
        if role == .custom { body["instructions"] = instructions }
        auth.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes,response) = try await session.data(for: auth)
        guard !cancelled, !Task.isCancelled else { throw CancellationError() }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw VelaFailure("访问码无效或已过期，请到设置里更新。") }
        if code == 429 { throw VelaFailure("会话数或用量已到限制，请稍后再试。") }
        guard (200..<300).contains(code), bytes.count < 8192,
              let ticket = try? JSONDecoder().decode(Ticket.self, from: bytes).ticket,
              !ticket.isEmpty, !ticket.contains(where: \.isWhitespace),
              var parts = URLComponents(url: base.appendingPathComponent("live"), resolvingAgainstBaseURL: false) else {
            throw VelaFailure("未取得会话凭证（HTTP \(code)），请核对服务和角色设置。")
        }
        parts.scheme = base.scheme == "https" ? "wss" : "ws"
        guard let url = parts.url else { throw VelaFailure("会话地址无效") }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 2 * 1024 * 1024
        socket = task
        task.resume()
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard !cancelled, let socket else { throw CancellationError() }
        try await socket.send(message)
    }
    func receive() async throws -> VelaPacket {
        guard !cancelled, let socket else { throw CancellationError() }
        let data: Data
        switch try await socket.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw VelaFailure("收到未知数据")
        }
        return try JSONDecoder().decode(VelaPacket.self, from: data)
    }
    func close() {
        cancelled = true
        socket?.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
#endif
