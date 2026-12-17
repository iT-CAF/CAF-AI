import Foundation
import UIKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers

/// Something the user attached to a message. Image files live in Documents/Attachments.
struct Attachment: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case image, video, document }
    var id = UUID()
    var kind: Kind
    var name: String
    var images: [String] = []      // JPEG files (one for a photo, several frames for a video)
    var text: String?              // extracted document text

    var thumbnail: String? { images.first }
}

enum AttachmentProcessor {
    static var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = docs.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func url(_ file: String) -> URL { dir.appendingPathComponent(file) }

    static func data(_ file: String) -> Data? { try? Data(contentsOf: url(file)) }

    /// Downscales to at most 1280px and stores as JPEG.
    static func storeImage(_ image: UIImage) -> String? {
        let maxSide: CGFloat = 1280
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.8) else { return nil }
        let file = UUID().uuidString + ".jpg"
        do { try jpeg.write(to: url(file)); return file } catch { return nil }
    }

    static func image(from data: Data, name: String = "صورة") -> Attachment? {
        guard let ui = UIImage(data: data), let file = storeImage(ui) else { return nil }
        return Attachment(kind: .image, name: name, images: [file])
    }

    /// Extracts evenly spaced frames so any vision model can "watch" the video.
    static func video(at videoURL: URL, name: String = "فيديو", frames: Int = 8) async -> Attachment? {
        let asset = AVURLAsset(url: videoURL)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        var files: [String] = []
        let count = max(1, min(frames, Int(seconds.rounded(.up))))
        for i in 0..<count {
            let t = CMTime(seconds: seconds * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let result = try? await generator.image(at: t), let file = storeImage(UIImage(cgImage: result.image)) {
                files.append(file)
            }
        }
        guard !files.isEmpty else { return nil }
        return Attachment(kind: .video, name: "\(name) · \(Int(seconds)) ث", images: files)
    }

    /// Reads a picked file: image, video, PDF or text.
    static func file(at fileURL: URL) async -> Attachment? {
        let access = fileURL.startAccessingSecurityScopedResource()
        defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
        let name = fileURL.lastPathComponent
        let type = UTType(filenameExtension: fileURL.pathExtension) ?? .data

        if type.conforms(to: .image), let data = try? Data(contentsOf: fileURL) {
            return image(from: data, name: name)
        }
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + fileURL.pathExtension)
            try? FileManager.default.copyItem(at: fileURL, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            return await video(at: tmp, name: name)
        }
        if type.conforms(to: .pdf), let pdf = PDFDocument(url: fileURL) {
            var text = ""
            for i in 0..<min(pdf.pageCount, 60) {
                if let s = pdf.page(at: i)?.string { text += s + "\n\n" }
            }
            return Attachment(kind: .document, name: name, text: String(text.prefix(60_000)))
        }
        if let data = try? Data(contentsOf: fileURL) {
            let text = String(decoding: data.prefix(200_000), as: UTF8.self)
            return Attachment(kind: .document, name: name, text: String(text.prefix(60_000)))
        }
        return nil
    }
}
