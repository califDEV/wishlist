import Observation
import SwiftUI

/// Действия с готовым желанием. Один набор для карточки в списке и для экрана желания.
@MainActor
@Observable
final class WishActions {
    fileprivate var editing: Wish?
    fileprivate var deleting: Wish?
    fileprivate var errorMessage: String?

    @ObservationIgnored fileprivate let store: WishlistStore

    init(store: WishlistStore) {
        self.store = store
    }

    func edit(_ wish: Wish) { editing = wish }

    /// Сначала спросит подтверждение.
    func delete(_ wish: Wish) { deleting = wish }

    func toggleFulfilled(_ wish: Wish) {
        perform { try await $0.setFulfilled(!wish.isFulfilled, for: wish) }
    }

    fileprivate func confirmDelete(_ wish: Wish) {
        perform { try await $0.delete(wish) }
    }

    private func perform(_ action: @escaping @MainActor (WishlistStore) async throws -> Void) {
        Task {
            do { try await action(store) } catch { errorMessage = error.localizedDescription }
        }
    }
}

/// Пункты меню желания: для кнопки «…» и для долгого нажатия.
struct WishMenuItems: View {
    let wish: Wish
    @Environment(WishActions.self) private var actions

    var body: some View {
        Button("Изменить", systemImage: "pencil") { actions.edit(wish) }
        Button(
            wish.isFulfilled ? "Вернуть в желания" : "Отметить подаренным",
            systemImage: wish.isFulfilled ? "arrow.uturn.backward" : "gift"
        ) { actions.toggleFulfilled(wish) }
        Divider()
        Button("Удалить", systemImage: "trash", role: .destructive) { actions.delete(wish) }
    }
}

extension View {
    /// Окна, которые открывают действия. Ставится один раз, над навигацией.
    func wishActionsHost(_ actions: WishActions) -> some View {
        modifier(WishActionsHost(actions: actions))
    }
}

private struct WishActionsHost: ViewModifier {
    @Bindable var actions: WishActions
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .environment(actions)
            .sheet(item: $actions.editing) {
                WishEditorScreen(mode: .edit($0)).sharedState(app)
            }
            .alert(
                "Удалить желание?",
                isPresented: Binding(
                    get: { actions.deleting != nil },
                    set: { if !$0 { actions.deleting = nil } }
                ),
                presenting: actions.deleting
            ) { wish in
                Button("Удалить", role: .destructive) { actions.confirmDelete(wish) }
                Button("Отмена", role: .cancel) {}
            } message: { wish in
                Text("«\(wish.title)» и его фото исчезнут навсегда.")
            }
            .errorAlert("Не получилось", message: $actions.errorMessage)
    }
}
