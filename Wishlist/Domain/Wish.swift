import Foundation

/// Одно желание. Модель не знает, где хранится: на диске или на сервере.
struct Wish: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    /// Чьё это желание (`Person.id`).
    var ownerID: UUID
    var title: String
    var note: String
    var price: Money?
    var links: [URL]
    /// Сами картинки лежат в `ImageStorage`, здесь только их идентификаторы.
    var imageIDs: [UUID]
    /// «Очень хочу»: такие желания показываются первыми.
    var isTopWish: Bool
    var isFulfilled: Bool
    let createdAt: Date
    /// Пригодится для синхронизации: побеждает более свежая версия.
    var updatedAt: Date
    /// Отметка об удалении: по ней желание исчезает и на втором телефоне.
    var deletedAt: Date?
}

extension Collection<Wish> {
    /// Сумма цен, отдельно по каждой валюте.
    var totals: [Money] {
        let prices = compactMap(\.price)
        return Currency.allCases.compactMap { currency in
            let amounts = prices.filter { $0.currency == currency }.map(\.amount)
            return amounts.isEmpty ? nil : Money(amount: amounts.reduce(0, +), currency: currency)
        }
    }

    /// «1 желание», «3 желания», «12 желаний».
    var countText: String {
        let word = switch (count % 100, count % 10) {
        case (11...14, _): "желаний"
        case (_, 1): "желание"
        case (_, 2...4): "желания"
        default: "желаний"
        }
        return "\(count) \(word)"
    }
}

extension URL {
    /// «ozon.ru» вместо длинного адреса.
    var shopName: String {
        guard let host = host() else { return absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
