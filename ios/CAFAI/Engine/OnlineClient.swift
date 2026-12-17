import Foundation
import UIKit
import Network
import Security

enum OnlineError: LocalizedError {
    case noKey
    case badURL
    case http(Int, String)
    case emptyImage

    var errorDescription: String? {
        switch self {
        case .noKey: return "أضف مفتاح API من الإعدادات ← المزوّدون ومفاتيح API."
        case .badURL: return "عنوان الخدمة غير صحيح."
        case .http(let code, let msg): return "خطأ من الخدمة (\(code)): \(msg)"
        case .emptyImage: return "لم ترجع الخدمة أي صورة."
        }
    }
}

/// OpenAI-compatible client (OpenAI, NVIDIA, Gemini, OpenRouter, Groq, DeepSeek, CAF AI desktop, …).
struct OnlineClient {
    let baseURL: String
    let apiKey: String

    init(baseURL: String, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }

    init(provider: Provider) {
        self.init(baseURL: provider.baseURL, apiKey: provider.apiKey)
    }

    private static func url(_ base: String, _ path: String) throws -> URL {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard let u = URL(string: b + path), u.scheme?.hasPrefix("http") == true else { throw OnlineError.badURL }
        return u
    }

    private func request(_ url: URL, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw OnlineError.noKey }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func errorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
            if let msg = obj["error"] as? String { return msg }
            if let msg = obj["detail"] as? String { return msg }
            if let msg = obj["message"] as? String { return msg }
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    private static func messagePayload(_ t: ChatTurn) -> [String: Any] {
        guard !t.images.isEmpty else { return ["role": t.role, "content": t.content] }
        var parts: [[String: Any]] = [["type": "text", "text": t.content]]
        for img in t.images {
            parts.append(["type": "image_url",
                          "image_url": ["url": "data:image/jpeg;base64,\(img.base64EncodedString())"]])
        }
        return ["role": t.role, "content": parts]
    }

    /// Streams a chat completion (SSE). Reasoning deltas are wrapped in <think>…</think>.
    func streamChat(model: String, turns: [ChatTurn], temperature: Double, maxTokens: Int,
                    onText: @escaping @Sendable (String) -> Void) async throws {
        let body: [String: Any] = ["model": model, "messages": turns.map(Self.messagePayload), "stream": true,
                                   "temperature": temperature, "max_tokens": maxTokens]
        let req = try request(Self.url(baseURL, "/chat/completions"), body: body, timeout: 180)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            throw OnlineError.http(status, Self.errorMessage(data))
        }
        var thinking = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                throw OnlineError.http(status, msg)
            }
            guard let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
            if let r = reasoning, !r.isEmpty {
                if !thinking { onText("<think>"); thinking = true }
                onText(r)
            }
            if let text = delta["content"] as? String, !text.isEmpty {
                if thinking { onText("</think>"); thinking = false }
                onText(text)
            }
        }
        if thinking { onText("</think>") }
    }

    /// Generates one image and returns its data.
    static func generateImage(provider: Provider, model: String, prompt: String) async throws -> Data {
        let client = OnlineClient(provider: provider)
        switch provider.imageAPI {
        case .none:
            throw OnlineError.http(0, "هذا المزوّد لا يدعم توليد الصور.")
        case .openAI:
            var body: [String: Any] = ["model": model, "prompt": prompt, "n": 1, "size": "1024x1024"]
            if model.hasPrefix("dall-e") { body["response_format"] = "b64_json" }
            let req = try client.request(url(provider.baseURL, "/images/generations"), body: body, timeout: 300)
            return try await fetchImage(req)
        case .nvidia:
            let base = provider.imageBaseURL.isEmpty ? "https://ai.api.nvidia.com/v1/genai" : provider.imageBaseURL
            var body: [String: Any] = ["prompt": prompt, "width": 1024, "height": 1024, "seed": Int.random(in: 0..<1_000_000)]
            if model.contains("schnell") { body["steps"] = 4 } else { body["steps"] = 30; body["cfg_scale"] = 3.5; body["mode"] = "base" }
            let req = try client.request(url(base, "/" + model), body: body, timeout: 300)
            return try await fetchImage(req)
        }
    }

    private static func fetchImage(_ req: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 { throw OnlineError.http(status, errorMessage(data)) }
        if let img = UIImage(data: data), img.size.width > 0 { return data }   // raw image response
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { throw OnlineError.emptyImage }
        if let b64 = findBase64(obj), let img = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) { return img }
        if let s = findURL(obj), let u = URL(string: s) {
            let (img, _) = try await URLSession.shared.data(from: u)
            return img
        }
        throw OnlineError.emptyImage
    }

    /// Finds the first long base64 string in common response shapes (data[].b64_json, artifacts[].base64, image, …).
    private static func findBase64(_ obj: Any) -> String? {
        if let d = obj as? [String: Any] {
            for key in ["b64_json", "base64", "image", "b64", "data"] {
                if let s = d[key] as? String, s.count > 500 { return s.hasPrefix("data:") ? String(s.split(separator: ",").last ?? "") : s }
            }
            for v in d.values { if let s = findBase64(v) { return s } }
        } else if let a = obj as? [Any] {
            for v in a { if let s = findBase64(v) { return s } }
        }
        return nil
    }

    private static func findURL(_ obj: Any) -> String? {
        if let d = obj as? [String: Any] {
            if let s = d["url"] as? String, s.hasPrefix("http") { return s }
            for v in d.values { if let s = findURL(v) { return s } }
        } else if let a = obj as? [Any] {
            for v in a { if let s = findURL(v) { return s } }
        }
        return nil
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
