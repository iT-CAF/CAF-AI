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

/// Developer log (like LM Studio's server logs): every request, status and error.
@MainActor
final class DevLog: ObservableObject {
    static let shared = DevLog()
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let title: String
        let detail: String
        let ok: Bool
    }
    @Published private(set) var entries: [Entry] = []

    nonisolated static func add(_ title: String, _ detail: String, ok: Bool) {
        Task { @MainActor in
            shared.entries.insert(Entry(title: title, detail: detail, ok: ok), at: 0)
            if shared.entries.count > 200 { shared.entries.removeLast() }
        }
    }

    func clear() { entries.removeAll() }
}

struct RemoteResult: Sendable {
    var tokens: Int
    var promptTokens: Int
    var stop: StopReason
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

    static func url(_ base: String, _ path: String) throws -> URL {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard let u = URL(string: b + path), u.scheme?.hasPrefix("http") == true else { throw OnlineError.badURL }
        return u
    }

    func request(_ url: URL, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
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
            if let det = obj["detail"] as? [[String: Any]], let msg = det.first?["msg"] as? String { return msg }
            if let msg = obj["message"] as? String { return msg }
        }
        let text = String(decoding: data.prefix(400), as: UTF8.self)
        return text.isEmpty ? "استجابة فارغة" : text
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
    @discardableResult
    func streamChat(model: String, turns: [ChatTurn], temperature: Double, maxTokens: Int,
                    onText: @escaping @Sendable (String) -> Void) async throws -> RemoteResult {
        var body: [String: Any] = ["model": model, "messages": turns.map(Self.messagePayload), "stream": true,
                                   "temperature": temperature, "max_tokens": maxTokens]
        body["stream_options"] = ["include_usage": true]
        let endpoint = try Self.url(baseURL, "/chat/completions")
        let req = try request(endpoint, body: body, timeout: 180)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            let msg = Self.errorMessage(data)
            // Some providers reject stream_options; retry once without it.
            if status == 400, msg.lowercased().contains("stream_options") {
                body.removeValue(forKey: "stream_options")
                return try await streamWithoutUsage(body: body, endpoint: endpoint, model: model, onText: onText)
            }
            DevLog.add("محادثة ✗ \(model)", "HTTP \(status) · \(endpoint.absoluteString)\n\(msg)", ok: false)
            throw OnlineError.http(status, msg)
        }
        return try await consume(bytes: bytes, model: model, endpoint: endpoint, onText: onText)
    }

    private func streamWithoutUsage(body: [String: Any], endpoint: URL, model: String,
                                    onText: @escaping @Sendable (String) -> Void) async throws -> RemoteResult {
        let req = try request(endpoint, body: body, timeout: 180)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            let msg = Self.errorMessage(data)
            DevLog.add("محادثة ✗ \(model)", "HTTP \(status)\n\(msg)", ok: false)
            throw OnlineError.http(status, msg)
        }
        return try await consume(bytes: bytes, model: model, endpoint: endpoint, onText: onText)
    }

    private func consume(bytes: URLSession.AsyncBytes, model: String, endpoint: URL,
                         onText: @escaping @Sendable (String) -> Void) async throws -> RemoteResult {
        var thinking = false
        var deltas = 0
        var result = RemoteResult(tokens: 0, promptTokens: 0, stop: .eos)
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                DevLog.add("محادثة ✗ \(model)", msg, ok: false)
                throw OnlineError.http(200, msg)
            }
            if let usage = obj["usage"] as? [String: Any] {
                result.tokens = usage["completion_tokens"] as? Int ?? result.tokens
                result.promptTokens = usage["prompt_tokens"] as? Int ?? result.promptTokens
            }
            guard let choices = obj["choices"] as? [[String: Any]], let choice = choices.first else { continue }
            if let reason = choice["finish_reason"] as? String {
                result.stop = reason == "length" ? .maxTokens : .eos
            }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
            if let r = reasoning, !r.isEmpty {
                if !thinking { onText("<think>"); thinking = true }
                onText(r)
                deltas += 1
            }
            if let text = delta["content"] as? String, !text.isEmpty {
                if thinking { onText("</think>"); thinking = false }
                onText(text)
                deltas += 1
            }
        }
        if thinking { onText("</think>") }
        if result.tokens == 0 { result.tokens = deltas }
        DevLog.add("محادثة ✓ \(model)", "\(endpoint.host ?? "") · \(result.promptTokens) رمز داخل · \(result.tokens) رمز خارج · \(result.stop.rawValue)", ok: true)
        return result
    }

    /// Non-streaming helper (used for summaries / titles).
    func complete(model: String, turns: [ChatTurn], maxTokens: Int = 600) async throws -> String {
        let buffer = StreamBuffer()
        try await streamChat(model: model, turns: turns, temperature: 0.3, maxTokens: maxTokens) { buffer.add($0) }
        return ChatStore.stripThinking(buffer.take()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Images

    /// Generates one image and returns its data.
    static func generateImage(provider: Provider, model: String, prompt: String) async throws -> Data {
        let client = OnlineClient(provider: provider)
        switch provider.imageAPI {
        case .none:
            throw OnlineError.http(0, "هذا المزوّد لا يدعم توليد الصور. اختر NVIDIA أو OpenAI من «المزوّدون».")
        case .openAI:
            let endpoint = try url(provider.baseURL, "/images/generations")
            var body: [String: Any] = ["model": model, "prompt": prompt, "n": 1, "size": "1024x1024"]
            if model.hasPrefix("dall-e") { body["response_format"] = "b64_json" }
            return try await fetchImage(try client.request(endpoint, body: body, timeout: 300), label: model)
        case .nvidia:
            let base = provider.imageBaseURL.isEmpty ? "https://ai.api.nvidia.com/v1/genai" : provider.imageBaseURL
            let endpoint = try url(base, "/" + model)
            let seed = Int.random(in: 0..<1_000_000)
            // Try the model's full parameter set first, then fall back to the minimal body.
            var variants: [[String: Any]] = []
            let m = model.lowercased()
            if m.contains("schnell") {
                variants.append(["prompt": prompt, "width": 1024, "height": 1024, "steps": 4, "seed": seed])
            } else if m.contains("flux.1-dev") || m.contains("flux.1-kontext") {
                variants.append(["prompt": prompt, "mode": "base", "cfg_scale": 3.5, "width": 1024, "height": 1024, "steps": 30, "seed": seed])
            } else if m.contains("klein") || m.contains("flux") {
                variants.append(["prompt": prompt, "width": 1024, "height": 1024, "seed": seed])
            } else if m.contains("stable-diffusion") || m.contains("sdxl") || m.contains("sd3") {
                variants.append(["prompt": prompt, "cfg_scale": 5, "steps": 30, "seed": seed])
            }
            variants.append(["prompt": prompt])
            var lastError: Error = OnlineError.emptyImage
            for (i, body) in variants.enumerated() {
                do {
                    return try await fetchImage(try client.request(endpoint, body: body, timeout: 300), label: model)
                } catch OnlineError.http(let code, let msg) where (code == 400 || code == 422) && i < variants.count - 1 {
                    lastError = OnlineError.http(code, msg)
                    continue
                } catch {
                    throw error
                }
            }
            throw lastError
        }
    }

    private static func fetchImage(_ req: URLRequest, label: String) async throws -> Data {
        let started = Date()
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let host = req.url?.absoluteString ?? ""
        if status >= 400 {
            let msg = errorMessage(data)
            DevLog.add("صورة ✗ \(label)", "HTTP \(status) · \(host)\n\(msg)", ok: false)
            throw OnlineError.http(status, msg)
        }
        if UIImage(data: data) != nil {
            DevLog.add("صورة ✓ \(label)", "\(host) · \(Int(Date().timeIntervalSince(started))) ث", ok: true)
            return data
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            DevLog.add("صورة ✗ \(label)", "استجابة غير مفهومة: \(errorMessage(data))", ok: false)
            throw OnlineError.emptyImage
        }
        if let reason = findValue(obj, key: "finishReason") as? String, reason.uppercased().contains("FILTER") {
            DevLog.add("صورة ✗ \(label)", "حُجبت بفلتر المحتوى", ok: false)
            throw OnlineError.http(status, "رفض فلتر المحتوى عند المزوّد هذا الوصف. جرّب صياغة أخرى (بالإنجليزية أفضل).")
        }
        if let b64 = findBase64(obj), let img = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), UIImage(data: img) != nil {
            DevLog.add("صورة ✓ \(label)", "\(host) · \(Int(Date().timeIntervalSince(started))) ث", ok: true)
            return img
        }
        if let s = findURL(obj), let u = URL(string: s) {
            let (img, _) = try await URLSession.shared.data(from: u)
            if UIImage(data: img) != nil {
                DevLog.add("صورة ✓ \(label)", host, ok: true)
                return img
            }
        }
        DevLog.add("صورة ✗ \(label)", "لا توجد صورة في الرد: \(String(decoding: data.prefix(300), as: UTF8.self))", ok: false)
        throw OnlineError.emptyImage
    }

    private static func findValue(_ obj: Any, key: String) -> Any? {
        if let d = obj as? [String: Any] {
            if let v = d[key] { return v }
            for v in d.values { if let r = findValue(v, key: key) { return r } }
        } else if let a = obj as? [Any] {
            for v in a { if let r = findValue(v, key: key) { return r } }
        }
        return nil
    }

    /// Finds the first long base64 string in common response shapes (data[].b64_json, artifacts[].base64, image, …).
    private static func findBase64(_ obj: Any) -> String? {
        if let d = obj as? [String: Any] {
            for key in ["b64_json", "base64", "image", "b64", "data", "image_base64"] {
                if let s = d[key] as? String, s.count > 500 {
                    return s.hasPrefix("data:") ? String(s.split(separator: ",").last ?? "") : s
                }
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
