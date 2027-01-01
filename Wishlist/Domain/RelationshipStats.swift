import Foundation

/// Сколько мы вместе. Всё считается от сохранённого дня начала отношений.
struct RelationshipStats: Equatable, Sendable {
    let start: Day
    /// Всего дней вместе.
    let totalDays: Int
    /// Полных лет, а сверх них полных месяцев и дней: «1 год, 2 месяца и 5 дней».
    let years: Int
    let months: Int
    let days: Int
    /// Ближайшая годовщина после сегодняшнего дня.
    let nextAnniversary: Day
    let daysUntilAnniversary: Int
    /// Сколько лет исполнится в эту годовщину.
    let nextAnniversaryNumber: Int
    let isAnniversaryToday: Bool
    /// Какая часть пути от прошлой годовщины до следующей уже пройдена: от 0 до 1.
    let yearProgress: Double

    /// `nil`, если день начала ещё не наступил.
    init?(start: Day, today: Day = .today(), calendar: Calendar = .current) {
        guard start <= today else { return nil }
        let from = start.date(calendar: calendar)
        let parts = calendar.dateComponents([.year, .month, .day], from: from, to: today.date(calendar: calendar))

        self.start = start
        totalDays = start.days(until: today, calendar: calendar)
        years = parts.year ?? 0
        months = parts.month ?? 0
        days = parts.day ?? 0

        func anniversary(_ number: Int) -> Day {
            Day(calendar.date(byAdding: .year, value: number, to: from) ?? from, calendar: calendar)
        }
        var number = max(1, years)
        while anniversary(number) <= today { number += 1 }

        nextAnniversaryNumber = number
        nextAnniversary = anniversary(number)
        daysUntilAnniversary = today.days(until: nextAnniversary, calendar: calendar)
        isAnniversaryToday = number > 1 && anniversary(number - 1) == today
        let yearLength = max(1, anniversary(number - 1).days(until: nextAnniversary, calendar: calendar))
        yearProgress = min(1, max(0, 1 - Double(daysUntilAnniversary) / Double(yearLength)))
    }

    var totalMonths: Int { years * 12 + months }

    /// «1 год, 0 месяцев и 0 дней»
    var breakdownText: String {
        "\(Plural.years(years)), \(Plural.months(months)) и \(Plural.days(days))"
    }
}
