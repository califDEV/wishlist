import Foundation

/// Адрес сервера и ключ приложения.
///
/// Сейчас это сервер на ноутбуке (`server/wishlist_server.py`): он доступен, пока телефон
/// в той же сети Wi-Fi, а ноутбук включён. Ключ лежит в `server/data/config.json`.
/// Вместо него можно подключить Supabase: как, написано в README.
///
/// Сюда вставляется только публичный ключ приложения. Пароли и секретные ключи
/// (например, `service_role` у Supabase) сюда вставлять нельзя.
enum Server {
    static let url = "http://MacBook-Pro-Andrej.local:8787"
    static let anonKey = "wl_Ycj1tESXfrb86UZnGIGxOOIAMkySlJx3"
}

struct ServerConfig: Sendable {
    let url: URL
    let anonKey: String

    /// `nil`, пока адрес и ключ не вписаны: приложение работает только на телефоне.
    static let current: ServerConfig? = {
        let key = Server.anonKey.trimmed
        guard let url = URL(string: Server.url.trimmed), url.host() != nil, !key.isEmpty else { return nil }
        return ServerConfig(url: url, anonKey: key)
    }()
}
