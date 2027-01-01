import ImageIO
import Observation
import SwiftUI
import UIKit

/// Достаёт картинки из хранилища, уменьшает под экран и держит в памяти.
@MainActor
@Observable
final class ImageLoader {
    @ObservationIgnored private let storage: any ImageStorage
    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()

    init(storage: any ImageStorage) {
        self.storage = storage
        cache.countLimit = 120
    }

    func image(for id: UUID, maxPixels: Int) async -> UIImage? {
        let key = "\(id.uuidString)-\(maxPixels)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let data = try? await storage.data(for: id),
              let image = await ImageResizer.image(from: data, maxPixels: maxPixels) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

enum ImageResizer {
    /// Фото с камеры весит мегабайты. Для вишлиста хватает JPEG до 1600 точек.
    @concurrent
    static func jpeg(from data: Data) async -> Data? {
        downsample(data, maxPixels: 1600)?.jpegData(compressionQuality: 0.82)
    }

    @concurrent
    static func image(from data: Data, maxPixels: Int) async -> UIImage? {
        downsample(data, maxPixels: maxPixels)
    }

    private static func downsample(_ data: Data, maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Картинка из хранилища по идентификатору.
struct StoredImage: View {
    let id: UUID
    let maxPixels: Int
    var contentMode: ContentMode = .fill

    @Environment(ImageLoader.self) private var loader
    @State private var image: UIImage?
    @State private var didFail = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else if didFail {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Фото не открылось")
            }
        }
        .task(id: id) {
            var loaded = await loader.image(for: id, maxPixels: maxPixels)
            // Фото партнёра может ещё загружаться на сервер: пробуем несколько раз.
            for _ in 0..<3 where loaded == nil && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                loaded = await loader.image(for: id, maxPixels: maxPixels)
            }
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) {
                image = loaded
                didFail = loaded == nil
            }
        }
    }
}
