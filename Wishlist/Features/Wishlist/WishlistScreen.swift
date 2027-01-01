import SwiftUI

/// Желания обоих в одной ленте. Можно оставить только чьи-то.
struct WishlistScreen: View {
    let store: WishlistStore

    @State private var actions: WishActions
    /// `nil` — показаны оба.
    @State private var filter: Role?
    @State private var isAdding = false
    @Namespace private var zoom
    @Environment(AppModel.self) private var app

    init(store: WishlistStore) {
        self.store = store
        _actions = State(initialValue: WishActions(store: store))
    }

    var body: some View {
        let addingRole = filter ?? store.couple.me.role
        NavigationStack {
            content
                .background(Shared.background)
                .navigationTitle("Желания")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { SyncBadge() }
                }
                .floatingAdd("Добавить желание", role: addingRole, zoomIn: zoom) { isAdding = true }
                .navigationDestination(for: Wish.ID.self) { id in
                    WishDetailScreen(wishID: id).zoomDestination(id: id, in: zoom)
                }
        }
        .sheet(isPresented: $isAdding) {
            // Новое желание должно быть видно сразу: если открыт чужой список, переключаемся.
            WishEditorScreen(mode: .create(addingRole)) { role in
                if filter != nil { filter = role }
            }
            .sharedState(app)
            .zoomDestination(id: "add", in: zoom)
        }
        .wishActionsHost(actions)
        .sensoryFeedback(.success, trigger: store.wishes.count) { $1 > $0 && store.phase == .ready }
    }

    @ViewBuilder
    private var content: some View {
        switch store.phase {
        case .loading:
            Color.clear
        case .failed(let message):
            ContentUnavailableView {
                Label("Список не открылся", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Открыть ещё раз") { Task { await store.load() } }
            }
        case .ready:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ChoiceBar(options: options, selection: $filter)
                    WishGrid(filter: filter, zoom: zoom)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 110)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var options: [ChoiceBar<Role?>.Option] {
        [.init(value: nil, title: "Вместе")] + store.couple.roles.map {
            .init(value: $0, title: store.couple.person($0).name, fill: $0.accent, text: $0.onAccent)
        }
    }
}
