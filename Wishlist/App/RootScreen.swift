import SwiftUI

/// Четыре раздела приложения.
struct RootScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            HomeScreen()
                .tabItem { Label("Мы", systemImage: "heart.fill") }
                .tag(AppModel.Tab.home)
            ChatScreen()
                .tabItem { Label("Чат", systemImage: "bubble.fill") }
                .tag(AppModel.Tab.chat)
                .badge(app.chat.unreadCount)
            WishlistScreen(store: app.wishlist)
                .tabItem { Label("Желания", systemImage: "gift.fill") }
                .tag(AppModel.Tab.wishes)
            DatesScreen()
                .tabItem { Label("Даты", systemImage: "calendar") }
                .tag(AppModel.Tab.dates)
        }
        .tint(app.wishlist.couple.me.role.accent)
        .onChange(of: app.chat.unreadCount) { _, count in
            app.notifier.setBadge(count)
        }
        .alert(
            "Вишлист",
            isPresented: Binding(get: { app.notice != nil }, set: { if !$0 { app.notice = nil } })
        ) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(app.notice ?? "")
        }
    }
}
