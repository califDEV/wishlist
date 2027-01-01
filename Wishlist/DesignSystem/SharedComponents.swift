import PhotosUI
import SwiftUI

/// Состояние синхронизации. Пока всё в порядке, его не видно.
struct SyncBadge: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let sync = app.sync, app.wishlist.couple.isShared {
            switch sync.status {
            case .offline:
                label("Нет сети", symbol: "wifi.slash", detail: sync.pending.isEmpty ? nil : "\(sync.pending.count)")
            case .failed:
                label("Ошибка", symbol: "exclamationmark.triangle", detail: nil)
            case .syncing where !sync.pending.isEmpty:
                ProgressView().controlSize(.small)
            default:
                EmptyView()
            }
        }
    }

    private func label(_ text: String, symbol: String, detail: String?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(detail.map { "\(text) · \($0)" } ?? text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Shared.wash, in: .capsule)
        .accessibilityLabel(detail == nil ? text : "\(text). Ждут отправки: \(detail ?? "")")
    }
}

/// Аватарка человека. Пока фото нет — первая буква имени в его цвете.
struct PersonBadge: View {
    let person: Person
    var size: CGFloat = 44

    var body: some View {
        Text(person.name.prefix(1).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
            .foregroundStyle(person.role.accent)
            .frame(width: size, height: size)
            .background(person.role.wash, in: .circle)
            .overlay {
                if let id = person.avatarID {
                    StoredImage(id: id, maxPixels: 400)
                        .frame(width: size, height: size)
                        .clipShape(.circle)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Число, которое добегает до значения, а не просто появляется.
struct CountingText: View, @preconcurrency Animatable {
    var value: Double

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(Int(value.rounded()).formatted(.number.locale(Locale(identifier: "ru_RU"))))
            .monospacedDigit()
    }
}

extension View {
    /// Галерея, из которой берётся одно фото. Отдаёт его уже уменьшенным.
    func photoPicker(isPresented: Binding<Bool>, onPick: @escaping (Data) -> Void) -> some View {
        modifier(PhotoPickerModifier(isPresented: isPresented, onPick: onPick))
    }
}

private struct PhotoPickerModifier: ViewModifier {
    @Binding var isPresented: Bool
    let onPick: (Data) -> Void

    @State private var selection: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $selection, matching: .images)
            .onChange(of: selection) { _, item in
                guard let item else { return }
                selection = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let jpeg = await ImageResizer.jpeg(from: data) {
                        onPick(jpeg)
                    }
                }
            }
    }
}
