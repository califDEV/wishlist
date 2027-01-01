import Foundation
import os

/// Живой канал Supabase Realtime поверх веб-сокета.
/// Сообщает, что в базе что-то изменилось, и передаёт «печатает…» между двумя телефонами.
@MainActor
final class RealtimeClient {
    enum Event: Sendable {
        case connected(Bool)
        /// В таблицах пары что-то изменилось: пора забрать изменения.
        case changed
        case typing(UUID)
    }

    var onEvent: (Event) -> Void = { _ in }

    private let config: ServerConfig
    private let token: @Sendable () async throws -> String
    private let log = Logger(subsystem: "com.wishlist.couple", category: "realtime")

    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var couple: UUID?
    private var lastMessageAt = Date.now
    private var ref = 0

    init(config: ServerConfig, token: @escaping @Sendable () async throws -> String) {
        self.config = config
        self.token = token
    }

    func connect(couple: UUID) {
        guard self.couple != couple || task == nil else { return }
        disconnect()
        self.couple = couple
        task = Task { await run(couple) }
    }

    func disconnect() {
        task?.cancel()
        task = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        couple = nil
    }

    /// Мгновенное сообщение второму телефону. В базу не попадает.
    func broadcast(_ event: String, member: UUID) {
        guard let couple, socket != nil else { return }
        let payload: [String: Any] = ["type": "broadcast", "event": event, "payload": ["member": member.serverText]]
        Task { try? await push(topic: Self.liveTopic(couple), event: "broadcast", payload: payload) }
    }

    // MARK: Соединение

    private static func tablesTopic(_ couple: UUID) -> String { "realtime:tables:\(couple.serverText)" }
    private static func liveTopic(_ couple: UUID) -> String { "realtime:couple:\(couple.serverText)" }

    /// Держит соединение, пока не отключат: после обрыва подключается снова, всё реже.
    private func run(_ couple: UUID) async {
        var delay = 1.0
        while !Task.isCancelled {
            do {
                try await session(couple)
                delay = 1
            } catch {
                log.info("Канал закрылся: \(error.localizedDescription, privacy: .public)")
            }
            if Task.isCancelled { break }
            onEvent(.connected(false))
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 30)
        }
    }

    private func session(_ couple: UUID) async throws {
        let accessToken = try await token()
        var components = URLComponents(url: config.url.appending(path: "realtime/v1/websocket"), resolvingAgainstBaseURL: false)
        components?.scheme = config.url.scheme == "http" ? "ws" : "wss"
        components?.queryItems = [.init(name: "apikey", value: config.anonKey), .init(name: "vsn", value: "1.0.0")]
        guard let url = components?.url else { throw URLError(.badURL) }

        let socket = URLSession.shared.webSocketTask(with: url)
        self.socket = socket
        lastMessageAt = .now
        socket.resume()
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            if self.socket === socket { self.socket = nil }
        }

        // Первый канал следит за таблицами. Что именно можно видеть, решают правила доступа в базе.
        let id = couple.serverText
        let tables = ["wishes", "events", "messages", "members"].map {
            ["event": "*", "schema": "public", "table": $0, "filter": "couple_id=eq.\(id)"]
        } + [["event": "*", "schema": "public", "table": "couples", "filter": "id=eq.\(id)"]]
        try await push(topic: Self.tablesTopic(couple), event: "phx_join", payload: [
            "config": ["postgres_changes": tables, "broadcast": ["self": false], "presence": ["key": ""]],
            "access_token": accessToken,
        ])
        // Второй — закрытый канал пары для «печатает…»: сервер пускает в него только двоих.
        try await push(topic: Self.liveTopic(couple), event: "phx_join", payload: [
            "config": ["private": true, "broadcast": ["self": false, "ack": false], "presence": ["key": ""]],
            "access_token": accessToken,
        ])

        let heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard let self, !Task.isCancelled else { return }
                // Сервер молчит дольше двух пульсов: соединение умерло, хотя сокет этого ещё не знает.
                if Date.now.timeIntervalSince(self.lastMessageAt) > 70 {
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
                try? await self.push(topic: "phoenix", event: "heartbeat", payload: [:])
            }
        }
        defer { heartbeat.cancel() }

        // Ключ доступа живёт час. Через 45 минут переподключаемся со свежим.
        let deadline = Date.now.addingTimeInterval(45 * 60)
        while Date.now < deadline {
            let message = try await socket.receive()
            lastMessageAt = .now
            if case .string(let text) = message {
                try handle(text, couple: couple)
            }
        }
    }

    private func push(topic: String, event: String, payload: [String: Any]) async throws {
        guard let socket else { throw URLError(.networkConnectionLost) }
        ref += 1
        let message: [String: Any] = ["topic": topic, "event": event, "payload": payload, "ref": "\(ref)"]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func handle(_ text: String, couple: UUID) throws {
        guard let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let event = json["event"] as? String else { return }
        let topic = json["topic"] as? String ?? ""
        let payload = json["payload"] as? [String: Any] ?? [:]
        let isTables = topic == Self.tablesTopic(couple)

        switch event {
        case "phx_reply":
            guard topic != "phoenix" else { return }
            if payload["status"] as? String == "ok" {
                if isTables { onEvent(.connected(true)) }
            } else {
                log.error("Канал \(topic, privacy: .public) не открылся: \(text, privacy: .public)")
                if isTables { throw URLError(.cannotConnectToHost) }
            }
        case "postgres_changes":
            onEvent(.changed)
        case "broadcast":
            let inner = payload["payload"] as? [String: Any]
            guard let member = (inner?["member"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            switch payload["event"] as? String {
            case "typing": onEvent(.typing(member))
            case "refresh": onEvent(.changed)
            default: break
            }
        case "phx_error", "phx_close":
            if isTables { throw URLError(.networkConnectionLost) }
        case "system":
            if payload["status"] as? String == "error" {
                log.error("Realtime: \(text, privacy: .public)")
            }
        default:
            break
        }
    }
}
