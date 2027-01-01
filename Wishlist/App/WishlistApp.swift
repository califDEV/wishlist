import BackgroundTasks
import SwiftUI

@main
struct WishlistApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    /// Имя фоновой задачи. То же имя записано в `Config/Info.plist`.
    private static let refreshTask = "com.wishlist.couple.refresh"

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .sharedState(app)
                .task { await app.start() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                app.setActive(true)
            case .background:
                app.setActive(false)
                scheduleRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            await app.backgroundRefresh()
        }
    }

    /// Просит систему иногда будить приложение: так сообщения доходят, даже когда оно закрыто.
    /// Когда именно — решает iOS.
    private func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

extension View {
    /// Общее состояние для экранов. Ставится на корень и на каждое окно (`sheet`):
    /// полагаться на то, что окно унаследует его само, нельзя, без него экран падает.
    func sharedState(_ app: AppModel) -> some View {
        // Тёмная тема одна на всё приложение, она задана в Config/Info.plist.
        fontDesign(.rounded)
            .environment(app)
            .environment(app.wishlist)
            .environment(app.events)
            .environment(app.chat)
            .environment(app.images)
    }
}
