import PhotosUI
import SwiftUI

/// Лента фото в форме. Первое фото становится обложкой.
struct PhotoStrip: View {
    @Binding var photos: [WishDraft.Photo]
    @Binding var isImporting: Bool
    @Binding var errorMessage: String?

    @State private var selection: [PhotosPickerItem] = []

    private let size: CGFloat = 96

    var body: some View {
        // Копия для PhotosPicker: его содержимое собирается вне главного потока.
        let isImporting = isImporting
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(photos) { photo in
                    DraftPhotoView(photo: photo)
                        .frame(width: size, height: size)
                        .clipShape(.rect(cornerRadius: 12))
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                        .overlay(alignment: .topTrailing) {
                            Button("Убрать фото", systemImage: "xmark.circle.fill") {
                                withAnimation(.snappy) { photos.removeAll { $0.id == photo.id } }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .frame(width: 44, height: 44, alignment: .topTrailing)
                            .padding(4)
                        }
                }
                PhotosPicker(selection: $selection, maxSelectionCount: 10, matching: .images) {
                    VStack(spacing: 8) {
                        if isImporting {
                            ProgressView()
                        } else {
                            Image(systemName: "photo.badge.plus").font(.title2)
                        }
                        Text(isImporting ? "Загружаем" : "Добавить фото")
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.center)
                    }
                    .frame(width: size, height: size)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.borderless)
                .disabled(isImporting)
            }
        }
        .scrollIndicators(.hidden)
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            selection = []
            Task { await importPhotos(items) }
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        isImporting = true
        defer { isImporting = false }
        var failures = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let jpeg = await ImageResizer.jpeg(from: data) {
                withAnimation(.snappy) { photos.append(.init(id: UUID(), newData: jpeg)) }
            } else {
                failures += 1
            }
        }
        if failures > 0 {
            errorMessage = "Не открылось фото: \(failures). Попробуйте выбрать другое."
        }
    }
}

/// Фото из формы: только что выбранное или уже сохранённое.
struct DraftPhotoView: View {
    let photo: WishDraft.Photo
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.15)
            .overlay {
                if photo.newData == nil {
                    StoredImage(id: photo.id, maxPixels: 700)
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .task {
                guard let data = photo.newData else { return }
                image = await ImageResizer.image(from: data, maxPixels: 700)
            }
    }
}
