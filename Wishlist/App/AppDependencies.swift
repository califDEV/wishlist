import Foundation

/// Единственное место, где выбирается, откуда приложение берёт данные.
struct AppDependencies: Sendable {
    /// Копия данных на телефоне.
    let cache: LocalCache
    let images: CachedImageStorage
    /// `nil`, если сервер не настроен: тогда всё живёт только на телефоне.
    let sync: SyncEngine?

    static let defaultDirectory = URL.applicationSupportDirectory.appending(path: "Wishlist")

    /// Только телефон, без сервера.
    static func local(directory: URL = defaultDirectory) -> AppDependencies {
        AppDependencies(
            cache: LocalCache(directory: directory),
            images: CachedImageStorage(local: LocalImageStorage(directory: directory)),
            sync: nil
        )
    }

    /// Телефон и сервер из `Server.swift`, если он там указан.
    @MainActor
    static func live(directory: URL = defaultDirectory) -> AppDependencies {
        let local = local(directory: directory)
        guard let config = ServerConfig.current else { return local }
        let sync = SyncEngine(api: SupabaseClient(config: config), cache: local.cache, images: local.images)
        return AppDependencies(cache: local.cache, images: local.images, sync: sync)
    }
}
