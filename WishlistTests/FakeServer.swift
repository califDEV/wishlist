import Foundation
@testable import Wishlist

/// Сервер в памяти: отвечает на те же запросы, что и Supabase, и ведёт себя как его база.
/// Время изменения ставит сам, удалённое не воскрешает, чужую пару не показывает.
final class FakeServer: URLProtocol, @unchecked Sendable {
    struct State {
        var couples: [String: [String: Any]] = [:]
        var members: [[String: Any]] = []
        var tables: [String: [String: [String: Any]]] = ["wishes": [:], "events": [:], "messages": [:]]
        var files: [String: Data] = [:]
        var clock = 0
        var isOffline = false
        var requests = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func reset() {
        lock.withLock { state = State() }
    }

    static func setOffline(_ isOffline: Bool) {
        lock.withLock { state.isOffline = isOffline }
    }

    static func rows(in table: String) -> [[String: Any]] {
        lock.withLock { Array(state.tables[table, default: [:]].values) }
    }

    static var fileCount: Int {
        lock.withLock { state.files.count }
    }

    // MARK: URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.body(of: request)
        let result: Result<(Int, Data), URLError> = Self.lock.withLock {
            if Self.state.isOffline { return .failure(URLError(.notConnectedToInternet)) }
            Self.state.requests += 1
            let (status, json) = Self.respond(to: request, body: body)
            return .success((status, json))
        }
        switch result {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let (status, data)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    // MARK: Ответы

    private static func respond(to request: URLRequest, body: Data) -> (Int, Data) {
        let url = request.url!
        let path = url.path.split(separator: "/").map(String.init)
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { $1 }
        )
        let user = (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer user-", with: "")
        let me = state.members.first { $0["user_id"] as? String == user }
        let myCouple = me?["couple_id"] as? String
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        func ok(_ value: Any = [String: Any]()) -> (Int, Data) {
            (200, (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
        }
        let denied: (Int, Data) = (403, Data(#"{"code":"42501","message":"denied"}"#.utf8))

        if path.starts(with: ["storage", "v1", "object"]) {
            let name = path.suffix(2).joined(separator: "/")
            guard let myCouple, name.hasPrefix(myCouple) || path.count == 4 else { return denied }
            switch request.httpMethod {
            case "POST": state.files[name] = body
            case "GET":
                guard let data = state.files[name] else { return (404, Data()) }
                return (200, data)
            default:
                for prefix in json["prefixes"] as? [String] ?? [] { state.files[prefix] = nil }
            }
            return ok()
        }

        guard path.starts(with: ["rest", "v1"]), path.count >= 3 else { return (404, Data()) }
        let table = path[2]

        if table == "rpc" {
            return rpc(path[3], json, user: user, me: me) ?? denied
        }

        switch (request.httpMethod, table) {
        case ("GET", "couples"):
            guard let myCouple, var couple = state.couples[myCouple] else { return ok([Any]()) }
            couple["members"] = state.members.filter { $0["couple_id"] as? String == myCouple }
            return ok([couple])

        case ("GET", _):
            guard let couple = query["couple_id"]?.replacingOccurrences(of: "eq.", with: ""), couple == myCouple else { return ok([Any]()) }
            let since = query["updated_at"].flatMap { ServerJSON.parseTimestamp($0.replacingOccurrences(of: "gte.", with: "")) }
            let rows = state.tables[table, default: [:]].values
                .filter { $0["couple_id"] as? String == couple }
                .filter { row in since.map { date(row["updated_at"]) >= $0 } ?? true }
                .sorted { date($0["updated_at"]) < date($1["updated_at"]) }
                .dropFirst(Int(query["offset"] ?? "0") ?? 0)
            return ok(Array(rows))

        case ("POST", _):
            var row = normalized(json)
            guard let id = row["id"] as? String, row["couple_id"] as? String == myCouple, myCouple != nil else { return denied }
            let old = state.tables[table]?[id]
            if let old {
                if (request.value(forHTTPHeaderField: "Prefer") ?? "").contains("ignore-duplicates") { return ok() }
                // Удалённое не возвращается.
                if !(old["deleted_at"] is NSNull), old["deleted_at"] != nil { row["deleted_at"] = old["deleted_at"] }
                row = old.merging(row) { $1 }
            }
            row["updated_at"] = tick()
            if table == "messages", old == nil {
                guard row["sender_id"] as? String == me?["id"] as? String else { return denied }
                row["created_at"] = row["updated_at"]
            }
            state.tables[table, default: [:]][id] = row
            return ok()

        case ("PATCH", "couples"):
            guard let myCouple else { return denied }
            state.couples[myCouple] = state.couples[myCouple]?.merging(normalized(json)) { $1 }
            return ok()

        case ("PATCH", "members"):
            let id = query["id"]?.replacingOccurrences(of: "eq.", with: "")
            if let index = state.members.firstIndex(where: { $0["id"] as? String == id && $0["couple_id"] as? String == myCouple }) {
                state.members[index].merge(json) { $1 }
            }
            return ok()

        default:
            return (404, Data())
        }
    }

    private static func rpc(_ name: String, _ json: [String: Any], user: String, me: [String: Any]?) -> (Int, Data)? {
        func ok(_ value: Any = [String: Any]()) -> (Int, Data) {
            (200, (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
        }
        let parameters = normalized(json)
        let myID = me?["id"] as? String
        let myCouple = me?["couple_id"] as? String

        switch name {
        case "create_couple":
            guard me == nil, let couple = parameters["p_couple"] as? String else { return nil }
            state.couples[couple] = ["id": couple, "started_on": parameters["p_started_on"] ?? NSNull(), "photo_id": NSNull()]
            let role = parameters["p_my_role"] as? String ?? "teal"
            state.members.append(member(parameters["p_me"], couple, user, parameters["p_my_name"], role))
            state.members.append(member(parameters["p_partner"], couple, NSNull(), parameters["p_partner_name"], role == "teal" ? "pink" : "teal"))
            return ok()

        case "join_couple":
            // Код в тестах — это id пары.
            guard me == nil, let index = state.members.firstIndex(where: {
                $0["couple_id"] as? String == parameters["p_code"] as? String && $0["user_id"] is NSNull
            }) else { return ok(["status": "invalid"]) }
            state.members[index]["user_id"] = user
            if let name = parameters["p_name"] as? String, !name.isEmpty { state.members[index]["name"] = name }
            return ok(["status": "ok"])

        case "remove_partner":
            guard let myCouple else { return nil }
            for index in state.members.indices
            where state.members[index]["couple_id"] as? String == myCouple && state.members[index]["id"] as? String != myID {
                state.members[index]["user_id"] = NSNull()
            }
            return ok()

        case "mark_delivered", "mark_read":
            guard let myCouple, let myID else { return nil }
            for (id, row) in state.tables["messages", default: [:]]
            where row["couple_id"] as? String == myCouple && row["sender_id"] as? String != myID {
                var row = row
                let key = name == "mark_read" ? "read_at" : "delivered_at"
                guard row[key] == nil || row[key] is NSNull else { continue }
                row[key] = tick()
                if row["delivered_at"] == nil || row["delivered_at"] is NSNull { row["delivered_at"] = row[key] }
                row["updated_at"] = row[key]
                state.tables["messages"]?[id] = row
            }
            return ok()

        case "delete_message":
            guard let id = parameters["p_id"] as? String, var row = state.tables["messages"]?[id],
                  row["sender_id"] as? String == myID else { return ok() }
            row["deleted_at"] = tick()
            row["updated_at"] = row["deleted_at"]
            row["text"] = ""
            row["image_id"] = NSNull()
            state.tables["messages"]?[id] = row
            return ok()

        case "edit_message":
            guard let id = parameters["p_id"] as? String, var row = state.tables["messages"]?[id],
                  row["sender_id"] as? String == myID, let text = parameters["p_text"] as? String else { return ok() }
            row["text"] = text
            row["edited_at"] = tick()
            row["updated_at"] = row["edited_at"]
            state.tables["messages"]?[id] = row
            return ok()

        case "react_message":
            guard let id = parameters["p_id"] as? String, var row = state.tables["messages"]?[id],
                  row["couple_id"] as? String == myCouple, row["sender_id"] as? String != myID else { return ok() }
            row["reaction"] = parameters["p_reaction"] ?? NSNull()
            row["updated_at"] = tick()
            state.tables["messages"]?[id] = row
            return ok()

        default:
            return nil
        }
    }

    private static func member(_ id: Any?, _ couple: String, _ user: Any, _ name: Any?, _ role: String) -> [String: Any] {
        [
            "id": id ?? "", "couple_id": couple, "user_id": user, "name": name ?? "", "role": role,
            "shares_last_seen": true, "shares_read_receipts": true, "last_seen_at": NSNull(), "avatar_id": NSNull(),
        ]
    }

    /// Время сервера в том виде, в каком его отдаёт Postgres: с микросекундами и смещением.
    private static func tick() -> String {
        state.clock += 1
        let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(state.clock) * 10)
        return ServerJSON.timestamp(date).replacingOccurrences(of: "Z", with: "456+00:00")
    }

    private static func date(_ value: Any?) -> Date {
        (value as? String).flatMap(ServerJSON.parseTimestamp) ?? .distantPast
    }

    /// Postgres хранит идентификаторы строчными буквами.
    private static func normalized(_ json: [String: Any]) -> [String: Any] {
        json.mapValues { value in
            if let text = value as? String, UUID(uuidString: text) != nil { return text.lowercased() }
            if let list = value as? [String] { return list.map { UUID(uuidString: $0) != nil ? $0.lowercased() : $0 } }
            return value
        }
    }
}
