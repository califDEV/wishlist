import Foundation
import Testing
@testable import Wishlist

struct RelationshipStatsTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func make(_ start: Day, _ today: Day) -> RelationshipStats? {
        RelationshipStats(start: start, today: today, calendar: calendar)
    }

    @Test func oneYearTogether() throws {
        let stats = try #require(make(Day(year: 2026, month: 1, day: 1), Day(year: 2027, month: 1, day: 1)))
        #expect(stats.totalDays == 365)
        #expect(stats.breakdownText == "1 год, 0 месяцев и 0 дней")
        #expect(stats.totalMonths == 12)
        #expect(stats.isAnniversaryToday)
        #expect(stats.nextAnniversary == Day(year: 2028, month: 1, day: 1))
        #expect(stats.daysUntilAnniversary == 365)
        #expect(stats.nextAnniversaryNumber == 2)
    }

    @Test func firstDayAndMiddleOfTheYear() throws {
        let first = try #require(make(Day(year: 2026, month: 3, day: 10), Day(year: 2026, month: 3, day: 10)))
        #expect(first.totalDays == 0)
        #expect(first.isAnniversaryToday == false)
        #expect(first.nextAnniversary == Day(year: 2027, month: 3, day: 10))

        let later = try #require(make(Day(year: 2024, month: 11, day: 20), Day(year: 2027, month: 1, day: 1)))
        #expect(later.breakdownText == "2 года, 1 месяц и 12 дней")
        #expect(later.totalMonths == 25)
        #expect(later.nextAnniversaryNumber == 3)
        #expect(later.nextAnniversary == Day(year: 2027, month: 11, day: 20))
        #expect(later.yearProgress > 0.1 && later.yearProgress < 0.13)
    }

    @Test func futureStartGivesNothing() {
        #expect(make(Day(year: 2027, month: 2, day: 1), Day(year: 2027, month: 1, day: 1)) == nil)
    }

    @Test func leapDayStartCelebratesOnFebruary28() throws {
        let stats = try #require(make(Day(year: 2024, month: 2, day: 29), Day(year: 2025, month: 2, day: 28)))
        #expect(stats.isAnniversaryToday)
        #expect(stats.nextAnniversary == Day(year: 2026, month: 2, day: 28))
    }

    @Test func pluralForms() {
        #expect(Plural.days(1) == "1 день")
        #expect(Plural.days(22) == "22 дня")
        #expect(Plural.days(11) == "11 дней")
        #expect(Plural.days(365) == "365 дней")
        #expect(Plural.years(5) == "5 лет")
        #expect(Plural.months(21) == "21 месяц")
    }
}

struct EventTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func event(_ day: Day, yearly: Bool = true) -> CoupleEvent {
        CoupleEvent(id: UUID(), kind: .other, title: "Событие", note: "", day: day, repeatsYearly: yearly, createdAt: .now, updatedAt: .now)
    }

    @Test func yearlyEventComesBackEveryYear() {
        let birthday = event(Day(year: 2000, month: 5, day: 12))
        let today = Day(year: 2027, month: 1, day: 1)
        #expect(birthday.nextOccurrence(from: today, calendar: calendar) == Day(year: 2027, month: 5, day: 12))
        #expect(birthday.nextOccurrence(from: Day(year: 2027, month: 5, day: 12), calendar: calendar) == Day(year: 2027, month: 5, day: 12))
        #expect(birthday.nextOccurrence(from: Day(year: 2027, month: 5, day: 13), calendar: calendar) == Day(year: 2028, month: 5, day: 12))
        #expect(birthday.age(on: Day(year: 2027, month: 5, day: 12)) == 27)
    }

    @Test func oneTimeEventPasses() {
        let trip = event(Day(year: 2027, month: 3, day: 1), yearly: false)
        #expect(trip.nextOccurrence(from: Day(year: 2027, month: 1, day: 1), calendar: calendar) == trip.day)
        #expect(trip.nextOccurrence(from: Day(year: 2027, month: 3, day: 2), calendar: calendar) == nil)
    }

    @Test func upcomingIsSortedByDaysLeft() {
        let today = Day(year: 2027, month: 1, day: 1)
        let list = [event(Day(year: 2020, month: 12, day: 31)), event(Day(year: 2020, month: 1, day: 2)), event(Day(year: 2020, month: 2, day: 29))]
        let upcoming = list.upcoming(from: today, calendar: calendar)
        #expect(upcoming.map(\.daysLeft) == [1, 58, 364])
        #expect(upcoming[0].whenText == "Завтра")
        // 29 февраля в обычный год отмечается 28-го.
        #expect(upcoming[1].day == Day(year: 2027, month: 2, day: 28))
    }
}

struct ServerFormatTests {
    @Test func postgresTimestampsAreParsed() throws {
        let micro = try #require(ServerJSON.parseTimestamp("2027-01-01T10:00:00.123456+00:00"))
        let plain = try #require(ServerJSON.parseTimestamp("2027-01-01T10:00:00+00:00"))
        let zulu = try #require(ServerJSON.parseTimestamp("2027-01-01T13:00:00.5+03:00"))
        #expect(abs(micro.timeIntervalSince(plain) - 0.123456) < 0.0001)
        #expect(abs(zulu.timeIntervalSince(plain) - 0.5) < 0.0001)
        #expect(ServerJSON.parseTimestamp(ServerJSON.timestamp(plain)) == plain)
        #expect(ServerJSON.timestamp(plain) == "2027-01-01T10:00:00.000Z")
    }

    @Test func wishRowKeepsEverythingAndSendsNulls() throws {
        let wish = Wish(
            id: UUID(), ownerID: UUID(), title: "Чай", note: "", price: nil, links: [URL(string: "https://ozon.ru/x")!],
            imageIDs: [UUID()], isTopWish: true, isFulfilled: false, createdAt: .now, updatedAt: .now
        )
        let data = try ServerJSON.encoder().encode(WishRow(wish, couple: UUID()))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // Пустая цена и отметка об удалении уходят как null, иначе сервер оставил бы старые значения.
        #expect(json["price_minor"] is NSNull)
        #expect(json["deleted_at"] is NSNull)
        #expect(json["is_top_wish"] as? Bool == true)
        #expect(json["owner_id"] != nil)
        #expect(json["updated_at"] == nil)
    }

    @Test func oldCoupleFileStillOpens() throws {
        let old = #"{"me":{"id":"11111111-1111-1111-1111-111111111111","name":"Саша"},"partner":{"id":"22222222-2222-2222-2222-222222222222","name":"Аня"}}"#
        let couple = try JSONDecoder().decode(Couple.self, from: Data(old.utf8))
        #expect(couple.me.role == .teal)
        #expect(couple.partner.role == .pink)
        #expect(couple.isShared == false)
        #expect(couple.partner.name == "Аня")
    }
}
