import Foundation

/// Календарный день без времени и часового пояса: начало отношений, день рождения.
struct Day: Hashable, Comparable, Codable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// «2026-01-01»: так день хранится в файле и на сервере.
    init?(string: String) {
        let parts = string.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    static func today(calendar: Calendar = .current) -> Day {
        Day(.now, calendar: calendar)
    }

    var string: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// «01.01.2026»
    var numericText: String {
        String(format: "%02d.%02d.%04d", day, month, year)
    }

    /// «1 января 2026 г.»
    var longText: String {
        date().formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU")))
    }

    /// «1 января»
    var dayMonthText: String {
        date().formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "ru_RU")))
    }

    /// Полдень этого дня: переход на летнее время не сдвинет дату.
    func date(calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? .distantPast
    }

    func days(until other: Day, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: date(calendar: calendar), to: other.date(calendar: calendar)).day ?? 0
    }

    func adding(days: Int, calendar: Calendar = .current) -> Day {
        Day(calendar.date(byAdding: .day, value: days, to: date(calendar: calendar)) ?? date(calendar: calendar), calendar: calendar)
    }

    static func < (lhs: Day, rhs: Day) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let day = Day(string: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Не день: \(text)"))
        }
        self = day
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

/// «1 день», «3 дня», «12 дней».
enum Plural {
    static func form(_ count: Int, _ one: String, _ few: String, _ many: String) -> String {
        switch (abs(count) % 100, abs(count) % 10) {
        case (11...14, _): many
        case (_, 1): one
        case (_, 2...4): few
        default: many
        }
    }

    static func dayWord(_ count: Int) -> String { form(count, "день", "дня", "дней") }
    static func days(_ count: Int) -> String { "\(count) \(dayWord(count))" }
    static func months(_ count: Int) -> String { "\(count) \(form(count, "месяц", "месяца", "месяцев"))" }
    static func years(_ count: Int) -> String { "\(count) \(form(count, "год", "года", "лет"))" }
}
