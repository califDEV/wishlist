import SwiftUI

struct WishDetailScreen: View {
    let wishID: Wish.ID

    @Environment(WishlistStore.self) private var store
    @Environment(WishActions.self) private var actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let wish = store.wish(id: wishID)
        ZStack {
            if let wish {
                content(wish, role: store.couple.role(of: wish.ownerID))
            }
        }
        // Желание удалили: возвращаемся к списку.
        .onChange(of: wish == nil) { _, isGone in
            if isGone { dismiss() }
        }
    }

    private func content(_ wish: Wish, role: Role) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !wish.imageIDs.isEmpty { photos(wish, role: role) }

                VStack(alignment: .leading, spacing: 16) {
                    Text(wish.title)
                        .font(.display(.largeTitle, weight: .bold))
                        .textSelection(.enabled)
                    if let price = wish.price {
                        Text(price.formatted)
                            .font(.display(.title2, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(role.accent)
                    }
                    HStack(spacing: 10) {
                        PersonBadge(person: store.couple.person(role), size: 32)
                        Text(wish.isTopWish ? "\(store.couple.person(role).name) очень хочет" : store.couple.person(role).name)
                            .foregroundStyle(.secondary)
                    }
                    if !wish.note.isEmpty {
                        Text(wish.note)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 20)

                if !wish.links.isEmpty { links(wish.links, role: role) }
            }
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Shared.background)
        .bottomAction { fulfilledButton(wish, role: role) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Действия", systemImage: "ellipsis") { WishMenuItems(wish: wish) }
            }
        }
        .tint(role.accent)
        .animation(.smooth, value: wish)
    }

    private func photos(_ wish: Wish, role: Role) -> some View {
        TabView {
            ForEach(wish.imageIDs, id: \.self) { id in
                StoredImage(id: id, maxPixels: 1600, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: wish.imageIDs.count > 1 ? .always : .never))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .aspectRatio(1, contentMode: .fit)
        .background(Shared.surface)
        .accessibilityLabel("Фото желания")
    }

    private func links(_ links: [URL], role: Role) -> some View {
        VStack(spacing: 0) {
            ForEach(links, id: \.self) { url in
                Link(destination: url) {
                    HStack {
                        Text(url.shopName).lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.body.weight(.medium))
                    .foregroundStyle(role.accent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Открыть магазин \(url.shopName)")
                if url != links.last { Divider().padding(.leading, 16) }
            }
        }
        .background(Shared.surface, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 20)
    }

    private func fulfilledButton(_ wish: Wish, role: Role) -> some View {
        Button {
            actions.toggleFulfilled(wish)
        } label: {
            Label(
                wish.isFulfilled ? "Вернуть в желания" : "Отметить подаренным",
                systemImage: wish.isFulfilled ? "arrow.uturn.backward" : "gift"
            )
        }
        .buttonStyle(RoleButtonStyle(role: role, isProminent: !wish.isFulfilled))
        .sensoryFeedback(.success, trigger: wish.isFulfilled) { $1 }
    }
}
