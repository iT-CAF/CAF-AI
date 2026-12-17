import Foundation
import Network
import Security

enum OnlineError: LocalizedError {
    case noKey
    case badURL
    case http(Int, String)
    case emptyImage

    var errorDescription: String? {
        switch self {
        case .noKey: return "أضف مفتاح API من الإعدادات ← الأونلاين."
        case .badURL: return "عنوان الخدمة غير صحيح."
        case .http(let code, let msg): return "خطأ من الخدمة (\(code)): \(msg)"
        case .emptyImage: return "لم ترجع الخدمة أي صورة."
        }
    }
}

/// OpenAI-compatible client (OpenAI, CAF AI desktop Local API, OpenRouter, Groq, …).
struct OnlineClient {
    let baseURL: String
    let apiKey: String

    private func url(_ path: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base + path), u.scheme?.hasPrefix("http") == true else { throw OnlineError.badURL }
        return u
    }

    private func request(_ path: String, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw OnlineError.noKey }
        var req = URLRequest(url: try url(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private static func errorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    /// Streams a chat completion (SSE). Calls `onText` for each delta.
    func streamChat(model: String, turns: [ChatTurn], temperature: Double, maxTokens: Int,
                    onText: @escaping @Sendable (String) -> Void) async throws {
        let messages = turns.map { ["role": $0.role, "content": $0.content] }
        let body: [String: Any] = ["model": model, "messages": messages, "stream": true,
                                   "temperature": temperature, "max_tokens": maxTokens]
        let req = try request("/chat/completions", body: body, timeout: 120)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            throw OnlineError.http(status, Self.errorMessage(data))
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            if let text = delta["content"] as? String, !text.isEmpty { onText(text) }
        }
    }

    /// Generates one image and returns PNG/JPEG data.
    func generateImage(model: String, prompt: String) async throws -> Data {
        var body: [String: Any] = ["model": model, "prompt": prompt, "n": 1, "size": "1024x1024"]
        if model.hasPrefix("dall-e") { body["response_format"] = "b64_json" }
        let req = try request("/images/generations", body: body, timeout: 240)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 { throw OnlineError.http(status, Self.errorMessage(data)) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (obj["data"] as? [[String: Any]])?.first else { throw OnlineError.emptyImage }
        if let b64 = first["b64_json"] as? String, let img = Data(base64Encoded: b64) { return img }
        if let s = first["url"] as? String, let u = URL(string: s) {
            let (img, _) = try await URLSession.shared.data(from: u)
            return img
        }
        throw OnlineError.emptyImage
    }
}

/// Tracks whether the device currently has internet.
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.isOnline = path.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "caf.network"))
    }
}

/// Minimal Keychain storage for the API key.
enum Keychain {
    private static let service = "com.itcaf.cafai"

    static func get(_ key: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func set(_ key: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
