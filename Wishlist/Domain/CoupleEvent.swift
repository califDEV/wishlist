import Foundation

/// Памятная дата пары.
struct CoupleEvent: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// День начала отношений. Не хранится отдельно: берётся из настроек пары.
        case relationshipStart = "relationship_start"
        case anniversary
        case birthday
        case firstDate = "first_date"
        case other

        var id: Self { self }

        /// То, что можно выбрать при создании события.
        static let selectable: [Kind] = [.birthday, .anniversary, .firstDate, .other]

        var title: String {
            switch self {
            case .relationshipStart: "Начало отношений"
            case .anniversary: "Годовщина"
            case .birthday: "День рождения"
            case .firstDate: "Первое свидание"
            case .other: "Памятная дата"
            }
        }

        var symbol: String {
            switch self {
            case .relationshipStart: "heart.fill"
            case .anniversary: "sparkles"
            case .birthday: "gift.fill"
            case .firstDate: "cup.and.saucer.fill"
            case .other: "star.fill"
            }
        }
    }

    let id: UUID
    var kind: Kind
    var title: String
    var note: String
    var day: Day
    var repeatsYearly: Bool
    /// Чей это день рождения: от этого зависит цвет.
    var personID: UUID?
    var imageID: UUID?
    let createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    /// Ближайший день, когда событие наступит. `nil`, если оно разовое и уже прошло.
    func nextOccurrence(from today: Day = .today(), calendar: Calendar = .current) -> Day? {
        guard repeatsYearly else { return day >= today ? day : nil }
        guard day < today else { return day }
        for year in [today.year, today.year + 1] {
            let candidate = Self.valid(year: year, month: day.month, day: day.day, calendar: calendar)
            if candidate >= today { return candidate }
        }
        return nil
    }

    /// Сколько лет исполнится событию в этот день.
    func age(on occurrence: Day) -> Int? {
        let years = occurrence.year - day.year
        return repeatsYearly && years > 0 ? years : nil
    }

    /// 29 февраля в обычный год отмечают 28-го.
    private static func valid(year: Int, month: Int, day: Int, calendar: Calendar) -> Day {
        let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .now
        let length = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
        return Day(year: year, month: month, day: min(day, length))
    }
}

/// Событие и день, когда оно наступит.
struct Occurrence: Identifiable, Hashable, Sendable {
    let event: CoupleEvent
    let day: Day
    let daysLeft: Int

    var id: UUID { event.id }

    /// «Сегодня», «Завтра», «Через 12 дней».
    var whenText: String {
        switch daysLeft {
        case 0: "Сегодня"
        case 1: "Завтра"
        default: "Через \(Plural.days(daysLeft))"
        }
    }

    /// «3 года», если событию есть что отсчитывать.
    var ageText: String? {
        event.age(on: day).map { Plural.years($0) }
    }
}

extension Collection<CoupleEvent> {
    /// Будущие события, ближайшие первыми.
    func upcoming(from today: Day = .today(), calendar: Calendar = .current) -> [Occurrence] {
        compactMap { event in
            event.nextOccurrence(from: today, calendar: calendar).map {
                Occurrence(event: event, day: $0, daysLeft: today.days(until: $0, calendar: calendar))
            }
        }
        .sorted { ($0.day, $0.event.title) < ($1.day, $1.event.title) }
    }
}
