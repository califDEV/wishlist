import SwiftUI

struct WishGrid: View {
    /// Чьи желания показать. `nil` — обоих.
    let filter: Role?
    let zoom: Namespace.ID

    @Environment(WishlistStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let active = store.wishes(for: filter, fulfilled: false)
        let fulfilled = store.wishes(for: filter, fulfilled: true)
        VStack(alignment: .leading, spacing: 40) {
            if active.isEmpty { empty(hasFulfilled: !fulfilled.isEmpty) } else { grid(active) }
            if !fulfilled.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Уже подарено")
                        .font(.display(.title3))
                        .accessibilityAddTraits(.isHeader)
                    grid(fulfilled)
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: active)
        .animation(.smooth(duration: 0.35), value: fulfilled)
    }

    private func grid(_ wishes: [Wish]) -> some View {
        let column = GridItem(.flexible(), spacing: 14, alignment: .top)
        return LazyVGrid(columns: Array(repeating: column, count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 26) {
            ForEach(wishes) { wish in
                WishTile(wish: wish, showsOwner: filter == nil, zoom: zoom)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
    }

    private func empty(hasFulfilled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hasFulfilled ? "Всё исполнено" : "Здесь пока пусто")
                .font(.display(.title2))
            Text(hasFulfilled
                ? "Самое время загадать что-нибудь ещё."
                : "Добавьте желание с фото, ссылкой и ценой, чтобы не гадать с подарком.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 24)
    }
}

private struct WishTile: View {
    let wish: Wish
    let showsOwner: Bool
    let zoom: Namespace.ID

    @Environment(WishlistStore.self) private var store

    var body: some View {
        let role = store.couple.role(of: wish.ownerID)
        NavigationLink(value: wish.id) {
            VStack(alignment: .leading, spacing: 10) {
                WishCover(wish: wish, role: role)
                    .opacity(wish.isFulfilled ? 0.5 : 1)
                    .zoomSource(id: wish.id, in: zoom)
                VStack(alignment: .leading, spacing: 3) {
                    if !wish.imageIDs.isEmpty {
                        Text(wish.title)
                            .font(.display(.subheadline))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 6) {
                        if showsOwner {
                            Circle().fill(role.accent).frame(width: 7, height: 7)
                            Text(store.couple.person(role).name).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let price = wish.price {
                            Text(price.formatted).monospacedDigit().lineLimit(1).layoutPriority(1)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(SoftPressStyle())
        .contextMenu { WishMenuItems(wish: wish) }
    }
}
