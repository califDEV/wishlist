import Foundation

/// Как данные выглядят в запросах к серверу: имена через подчёркивание, время в ISO 8601.
enum ServerJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(timestamp(date))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseTimestamp(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Не время: \(text)"))
            }
            return date
        }
        return decoder
    }

    /// «2027-01-01T10:00:00.123Z»
    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Postgres отдаёт микросекунды и смещение: «2027-01-01T10:00:00.123456+00:00».
    static func parseTimestamp(_ text: String) -> Date? {
        var base = text.replacingOccurrences(of: " ", with: "T")
        var fraction = 0.0
        if let match = base.firstMatch(of: /\.([0-9]+)/) {
            fraction = Double("0.\(match.1)") ?? 0
            base.removeSubrange(match.range)
        }
        guard let date = try? Date(base, strategy: .iso8601) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}

/// Ошибка сервера с кодом ответа.
struct APIError: LocalizedError, Sendable {
    let status: Int
    let code: String
    let message: String

    init(status: Int, body: Data) {
        self.status = status
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        code = ["error_code", "code", "error"].lazy.compactMap { json[$0] as? String }.first ?? ""
        message = ["msg", "message", "error_description", "error"].lazy.compactMap { json[$0] as? String }.first
            ?? String(data: body.prefix(200), encoding: .utf8) ?? ""
    }

    /// Повторять бесполезно: сервер понял запрос и отказал.
    var isPermanent: Bool {
        (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    var errorDescription: String? {
        switch code {
        case "invalid_credentials": "Неверная почта или пароль"
        case "email_not_confirmed": "Почта не подтверждена. Откройте ссылку из письма и войдите снова"
        case "user_already_exists", "email_exists": "Аккаунт с такой почтой уже есть. Войдите в него"
        case "weak_password": "Пароль слишком простой. Нужно хотя бы 6 символов"
        case "email_address_invalid", "validation_failed": "Проверьте адрес почты"
        case "over_email_send_rate_limit", "over_request_rate_limit": "Слишком много попыток. Подождите немного"
        case "signup_disabled": "Регистрация выключена в настройках сервера"
        default: message.isEmpty ? "Сервер ответил ошибкой \(status)" : message
        }
    }
}

extension Error {
    /// Нет сети или сервер не отвечает: стоит попробовать позже.
    var isOffline: Bool {
        self is URLError || (self as? APIError).map { !$0.isPermanent } ?? false
    }

    /// Текст для человека: без «The Internet connection appears to be offline».
    var userMessage: String {
        self is URLError ? "Нет связи с сервером. Проверьте интернет" : localizedDescription
    }
}
