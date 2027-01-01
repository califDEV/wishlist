import Foundation

enum Currency: String, Codable, CaseIterable, Identifiable, Sendable {
    case rub = "RUB"
    case usd = "USD"
    case eur = "EUR"
    case kzt = "KZT"
    case byn = "BYN"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rub: "₽ Рубль"
        case .usd: "$ Доллар"
        case .eur: "€ Евро"
        case .kzt: "₸ Тенге"
        case .byn: "Br Бел. рубль"
        }
    }
}

struct Money: Hashable, Codable, Sendable {
    var amount: Decimal
    var currency: Currency

    /// Всегда по-русски: «12 990 ₽». С настройками региона вышло бы «12.990 ₽», а это легко прочитать как 12,99.
    var formatted: String {
        amount.formatted(
            .currency(code: currency.rawValue)
            .presentation(.narrow)
            .precision(.fractionLength(0...2))
            .locale(Locale(identifier: "ru_RU"))
        )
    }
}
