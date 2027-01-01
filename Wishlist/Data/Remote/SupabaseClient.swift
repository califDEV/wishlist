import Foundation
import os

/// Вход в аккаунт. Хранится в связке ключей.
struct AuthSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: UUID
    var email: String
}

/// Где лежит вход в аккаунт между запусками.
struct SessionStore: Sendable {
    var load: @Sendable () -> AuthSession?
    var save: @Sendable (AuthSession?) -> Void

    static let keychain = SessionStore(
        load: { Keychain.read("session").flatMap { try? JSONDecoder().decode(AuthSession.self, from: $0) } },
        save: { session in
            if let session, let data = try? JSONEncoder().encode(session) {
                Keychain.write(data, for: "session")
            } else {
                Keychain.delete("session")
            }
        }
    )

    /// Готовый вход, который нельзя изменить: для тестов.
    static func fixed(_ session: AuthSession?) -> SessionStore {
        SessionStore(load: { session }, save: { _ in })
    }
}

/// Запросы к Supabase: вход, таблицы, функции и файлы. Без сторонних библиотек.
actor SupabaseClient {
    enum SignUpResult: Sendable {
        case signedIn
        /// Сервер отправил письмо: войти можно после перехода по ссылке.
        case confirmationRequired
    }

    nonisolated let config: ServerConfig
    /// Сообщает, когда вход появился или пропал (например, сервер отозвал его).
    nonisolated let sessionChanges: AsyncStream<AuthSession?>

    private let sessionContinuation: AsyncStream<AuthSession?>.Continuation
    private let urlSession: URLSession
    private let log = Logger(subsystem: "com.wishlist.couple", category: "server")
    private var refreshing: Task<AuthSession, any Error>?
    private(set) var session: AuthSession?

    private let sessionStore: SessionStore

    /// `protocols` подменяют сеть в тестах.
    init(config: ServerConfig, sessionStore: SessionStore = .keychain, protocols: [AnyClass] = []) {
        self.config = config
        self.sessionStore = sessionStore
        (sessionChanges, sessionContinuation) = AsyncStream.makeStream(of: AuthSession?.self)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        urlSession = URLSession(configuration: configuration)
        session = sessionStore.load()
    }

    // MARK: Связь

    /// Отвечает ли сервер. Первый такой запрос заодно вызывает вопрос iOS о доступе к локальной сети.
    func checkConnection() async throws {
        let url = config.url.appending(path: "health")
        do {
            let (_, response) = try await urlSession.data(from: url)
            log.notice("Сервер ответил: \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        } catch {
            log.error("Сервер недоступен: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// Пока человек отвечает на вопрос о локальной сети, iOS отклоняет запросы. Ждём и пробуем снова.
    private func waitForServer() async throws {
        for _ in 0..<8 {
            do { return try await checkConnection() } catch { try await Task.sleep(for: .seconds(1)) }
        }
        try await checkConnection()
    }

    // MARK: Вход

    func signUp(email: String, password: String) async throws -> SignUpResult {
        try await waitForServer()
        let body = try JSONEncoder().encode(["email": email, "password": password])
        let data = try await send("POST", "auth/v1/signup", body: body, authorized: false)
        guard let token = try? ServerJSON.decoder().decode(TokenResponse.self, from: data) else {
            return .confirmationRequired
        }
        store(token.session)
        return .signedIn
    }

    func signIn(email: String, password: String) async throws {
        try await waitForServer()
        let body = try JSONEncoder().encode(["email": email, "password": password])
        let data = try await send(
            "POST", "auth/v1/token", query: [.init(name: "grant_type", value: "password")], body: body, authorized: false
        )
        store(try ServerJSON.decoder().decode(TokenResponse.self, from: data).session)
    }

    func signOut() async {
        _ = try? await send("POST", "auth/v1/logout", query: [.init(name: "scope", value: "local")])
        store(nil)
    }

    /// Действующий ключ доступа. Обновляет его, если срок подходит к концу.
    func accessToken() async throws -> String {
        guard let session else { throw APIError(status: 401, body: Data()) }
        if session.expiresAt.timeIntervalSinceNow > 60 { return session.accessToken }
        return try await refresh().accessToken
    }

    private func refresh() async throws -> AuthSession {
        if let refreshing { return try await refreshing.value }
        guard let current = session else { throw APIError(status: 401, body: Data()) }

        let task = Task { () throws -> AuthSession in
            let body = try JSONEncoder().encode(["refresh_token": current.refreshToken])
            let data = try await self.send(
                "POST", "auth/v1/token", query: [.init(name: "grant_type", value: "refresh_token")], body: body, authorized: false
            )
            return try ServerJSON.decoder().decode(TokenResponse.self, from: data).session
        }
        refreshing = task
        defer { refreshing = nil }

        do {
            let fresh = try await task.value
            store(fresh)
            return fresh
        } catch let error as APIError where error.isPermanent {
            // Сервер больше не принимает этот вход: нужно войти заново.
            store(nil)
            throw error
        }
    }

    private func store(_ session: AuthSession?) {
        self.session = session
        sessionStore.save(session)
        sessionContinuation.yield(session)
    }

    // MARK: Запросы

    @discardableResult
    func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        contentType: String = "application/json",
        authorized: Bool = true
    ) async throws -> Data {
        var components = URLComponents(url: config.url.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw URLError(.badURL) }

        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
            if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let token = authorized ? try await accessToken() : config.anonKey
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            // Ключ доступа устарел раньше срока: обновляем и пробуем один раз.
            if status == 401, authorized, attempt == 0 {
                _ = try await refresh()
                continue
            }
            throw APIError(status: status, body: data)
        }
        throw URLError(.userAuthenticationRequired)
    }

    /// Запрос, на который сервер отвечает, только когда у партнёра появляются новости.
    func waitRequest(since: Date?) async throws -> URLRequest {
        var url = config.url.appending(path: "wishlist/v1/wait")
        if let since {
            // Запас на округление: телефон хранит время с точностью до миллисекунд, сервер — до микросекунд.
            url.append(queryItems: [.init(name: "since", value: ServerJSON.timestamp(since.addingTimeInterval(0.002)))])
        }
        var request = URLRequest(url: url)
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: Таблицы

    /// Пара этого аккаунта вместе с участниками. Чужие пары база не покажет.
    func fetchSpace() async throws -> SpaceRow? {
        let data = try await send("GET", "rest/v1/couples", query: [.init(name: "select", value: "*,members(*)")])
        return try ServerJSON.decoder().decode([SpaceRow].self, from: data).first
    }

    /// Строки, которые изменились с указанного момента.
    func changes<Row: Decodable & Sendable>(in table: String, couple: UUID, since: Date?) async throws -> [Row] {
        let pageSize = 500
        var rows: [Row] = []
        while true {
            var query: [URLQueryItem] = [
                .init(name: "select", value: "*"),
                .init(name: "couple_id", value: "eq.\(couple.serverText)"),
                .init(name: "order", value: "updated_at.asc,id.asc"),
                .init(name: "limit", value: "\(pageSize)"),
                .init(name: "offset", value: "\(rows.count)"),
            ]
            if let since {
                query.append(.init(name: "updated_at", value: "gte.\(ServerJSON.timestamp(since))"))
            }
            let data = try await send("GET", "rest/v1/\(table)", query: query)
            let page = try ServerJSON.decoder().decode([Row].self, from: data)
            rows += page
            if page.count < pageSize { return rows }
        }
    }

    /// Создаёт строку или заменяет существующую с тем же `id`: повтор не даёт дубликата.
    func upsert(_ row: some Encodable & Sendable, into table: String, ignoreDuplicates: Bool = false) async throws {
        let resolution = ignoreDuplicates ? "ignore-duplicates" : "merge-duplicates"
        try await send(
            "POST", "rest/v1/\(table)",
            query: [.init(name: "on_conflict", value: "id")],
            body: ServerJSON.encoder().encode(row),
            headers: ["Prefer": "resolution=\(resolution),return=minimal"]
        )
    }

    func update(_ table: String, id: UUID, fields: some Encodable & Sendable) async throws {
        try await send(
            "PATCH", "rest/v1/\(table)",
            query: [.init(name: "id", value: "eq.\(id.serverText)")],
            body: ServerJSON.encoder().encode(fields),
            headers: ["Prefer": "return=minimal"]
        )
    }

    /// Вызов функции базы.
    @discardableResult
    func call(_ function: String, _ parameters: some Encodable & Sendable = [String: String]()) async throws -> Data {
        try await send("POST", "rest/v1/rpc/\(function)", body: ServerJSON.encoder().encode(parameters))
    }

    func call<Result: Decodable & Sendable>(
        _ function: String, _ parameters: some Encodable & Sendable = [String: String](), as type: Result.Type
    ) async throws -> Result {
        try ServerJSON.decoder().decode(Result.self, from: try await call(function, parameters))
    }

    // MARK: Картинки

    private static let bucket = "couple-media"

    private func imagePath(_ id: UUID, couple: UUID) -> String {
        "\(couple.serverText)/\(id.serverText).jpg"
    }

    func uploadImage(_ data: Data, id: UUID, couple: UUID) async throws {
        do {
            try await send(
                "POST", "storage/v1/object/\(Self.bucket)/\(imagePath(id, couple: couple))",
                body: data, contentType: "image/jpeg"
            )
        } catch let error as APIError where error.status == 409 || error.code == "Duplicate" || error.code == "409" {
            // Файл уже загружен прошлой попыткой.
        }
    }

    func downloadImage(id: UUID, couple: UUID) async throws -> Data {
        try await send("GET", "storage/v1/object/authenticated/\(Self.bucket)/\(imagePath(id, couple: couple))")
    }

    func deleteImages(_ ids: [UUID], couple: UUID) async throws {
        guard !ids.isEmpty else { return }
        let body = try JSONEncoder().encode(["prefixes": ids.map { imagePath($0, couple: couple) }])
        try await send("DELETE", "storage/v1/object/\(Self.bucket)", body: body)
    }

    /// Удаляет все файлы пары. Нужно перед удалением самой пары.
    func deleteAllImages(couple: UUID) async throws {
        struct Listing: Encodable { let prefix: String; let limit = 1000 }
        struct Entry: Decodable { let name: String }
        // Не больше 20 тысяч файлов за раз: защита от бесконечного цикла, если удаление не сработало.
        for _ in 0..<20 {
            let body = try JSONEncoder().encode(Listing(prefix: "\(couple.serverText)/"))
            let data = try await send("POST", "storage/v1/object/list/\(Self.bucket)", body: body)
            let names = try JSONDecoder().decode([Entry].self, from: data).map(\.name)
            guard !names.isEmpty else { return }
            let prefixes = try JSONEncoder().encode(["prefixes": names.map { "\(couple.serverText)/\($0)" }])
            try await send("DELETE", "storage/v1/object/\(Self.bucket)", body: prefixes)
        }
    }
}

private struct TokenResponse: Decodable {
    struct User: Decodable {
        let id: UUID
        let email: String?
    }

    let accessToken: String
    let refreshToken: String
    let expiresIn: Double
    let user: User

    var session: AuthSession {
        AuthSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date.now.addingTimeInterval(expiresIn),
            userID: user.id,
            email: user.email ?? ""
        )
    }
}

extension UUID {
    /// Postgres пишет идентификаторы строчными буквами, и пути к файлам сравниваются как текст.
    var serverText: String { uuidString.lowercased() }
}
