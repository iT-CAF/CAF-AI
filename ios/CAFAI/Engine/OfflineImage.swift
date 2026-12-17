import Foundation
import UIKit
#if canImport(ImagePlayground)
import ImagePlayground
#endif

enum OfflineImageError: LocalizedError {
    case unavailable
    case failed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "توليد الصور بدون إنترنت يحتاج جهازًا يدعم Apple Intelligence (آيفون 15 برو فما فوق) بنظام iOS 18.4 أو أحدث، مع تفعيل Apple Intelligence. أو استخدم وضع الأونلاين."
        case .failed:
            return "تعذّر توليد الصورة على الجهاز. جرّب وصفًا آخر (بالإنجليزية أفضل)."
        }
    }
}

/// On-device image generation through Apple's Image Playground (ImageCreator).
enum OfflineImage {
    static var isSupported: Bool {
        #if canImport(ImagePlayground)
        if #available(iOS 18.4, *) { return true }
        #endif
        return false
    }

    static func generate(prompt: String) async throws -> Data {
        #if canImport(ImagePlayground)
        if #available(iOS 18.4, *) {
            do {
                let creator = try await ImageCreator()
                let style = creator.availableStyles.first ?? .illustration
                for try await image in creator.images(for: [.text(prompt)], style: style, limit: 1) {
                    if let data = UIImage(cgImage: image.cgImage).pngData() { return data }
                }
                throw OfflineImageError.failed
            } catch let e as OfflineImageError {
                throw e
            } catch {
                if let e = error as? ImageCreator.Error, case .notSupported = e { throw OfflineImageError.unavailable }
                throw OfflineImageError.failed
            }
        }
        #endif
        throw OfflineImageError.unavailable
    }
}
