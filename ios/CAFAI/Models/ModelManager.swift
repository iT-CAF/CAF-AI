import Foundation
import SwiftUI
import UIKit

/// Lists, downloads, imports and deletes GGUF models stored in Documents/Models (visible in the Files app).
@MainActor
final class ModelManager: NSObject, ObservableObject {
    static let shared = ModelManager()

    @Published private(set) var installed: [ModelInfo] = []
    @Published private(set) var progress: [String: Double] = [:]   // id -> 0...1
    @Published var lastError: String?
    @AppStorage("activeModelID") var activeModelID: String = ""

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskModel: [Int: ModelInfo] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 60 * 60 * 6
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }()

    static var modelsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }


    override init() {
        super.init()
        refresh()
    }

    func path(for model: ModelInfo) -> URL { Self.modelsDir.appendingPathComponent(model.fileName) }

    var activeModel: ModelInfo? { installed.first { $0.id == activeModelID } ?? installed.first }

    func isInstalled(_ m: ModelInfo) -> Bool { installed.contains { $0.id == m.id } }

    func refresh() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.modelsDir.path)) ?? []
        let ggufs = files.filter { $0.lowercased().hasSuffix(".gguf") }
        installed = ggufs.sorted().map { file in
            if let known = ModelCatalog.models.first(where: { $0.fileName == file }) { return known }
            let size = (try? FileManager.default.attributesOfItem(atPath: Self.modelsDir.appendingPathComponent(file).path)[.size] as? NSNumber)?.doubleValue ?? 0
            let name = (file as NSString).deletingPathExtension
            return ModelInfo(id: file, name: name, family: "مخصص", params: "—", sizeGB: size / 1_073_741_824,
                             ramGB: 0, arabic: 0, note: "نموذج مستورد", url: "",
                             thinking: name.lowercased().contains("qwen3"))
        }
        if !installed.contains(where: { $0.id == activeModelID }) {
            activeModelID = installed.first?.id ?? ""
        }
    }

    // MARK: Download

    func download(_ model: ModelInfo) {
        guard tasks[model.id] == nil, let url = URL(string: model.url) else { return }
        lastError = nil
        let task = session.downloadTask(with: url)
        tasks[model.id] = task
        taskModel[task.taskIdentifier] = model
        progress[model.id] = 0
        UIApplication.shared.isIdleTimerDisabled = true
        task.resume()
    }

    func download(customURL string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.hasPrefix("http") == true else {
            lastError = "الرابط غير صحيح"
            return
        }
        var file = url.lastPathComponent
        if !file.lowercased().hasSuffix(".gguf") { file += ".gguf" }
        let model = ModelInfo(id: file, name: (file as NSString).deletingPathExtension, family: "مخصص", params: "—",
                              sizeGB: 0, ramGB: 0, arabic: 0, note: "من رابط", url: url.absoluteString)
        download(model)
    }

    func cancel(_ model: ModelInfo) {
        tasks[model.id]?.cancel()
        tasks[model.id] = nil
        progress[model.id] = nil
        updateIdleTimer()
    }

    func isDownloading(_ model: ModelInfo) -> Bool { tasks[model.id] != nil }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = !tasks.isEmpty
    }

    // MARK: Import / delete

    func importFile(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "gguf" else {
            lastError = "اختر ملف نموذج بصيغة ‎.gguf"
            return
        }
        let dest = Self.modelsDir.appendingPathComponent(url.lastPathComponent)
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
            excludeFromBackup(dest)
            refresh()
            activeModelID = dest.lastPathComponent
        } catch {
            lastError = "تعذّر استيراد الملف: \(error.localizedDescription)"
        }
    }

    func delete(_ model: ModelInfo) {
        Task { await LlamaEngine.shared.unloadIfPath(path(for: model).path) }
        try? FileManager.default.removeItem(at: path(for: model))
        refresh()
    }

    private func excludeFromBackup(_ url: URL) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }
}

extension ModelManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let p = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        MainActor.assumeIsolated {
            if let m = taskModel[id] { progress[m.id] = p }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this method returns, so move it synchronously.
        let id = downloadTask.taskIdentifier
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let moved = (try? FileManager.default.moveItem(at: location, to: tmp)) != nil
        MainActor.assumeIsolated {
            guard let m = taskModel[id] else { return }
            if !moved || status >= 400 {
                lastError = "فشل تنزيل \(m.name) (رمز \(status))"
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            let dest = path(for: m)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: tmp, to: dest)
                excludeFromBackup(dest)
                refresh()
                if activeModelID.isEmpty || installed.count == 1 { activeModelID = m.id }
            } catch {
                lastError = "تعذّر حفظ النموذج: \(error.localizedDescription)"
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        MainActor.assumeIsolated {
            guard let m = taskModel.removeValue(forKey: id) else { return }
            tasks[m.id] = nil
            progress[m.id] = nil
            if let error = error as NSError?, error.code != NSURLErrorCancelled {
                lastError = "انقطع التنزيل: \(error.localizedDescription)"
            }
            updateIdleTimer()
        }
    }
}

extension LlamaEngine {
    func unloadIfPath(_ path: String) {
        if loadedModelPath == path { unload() }
    }
}
