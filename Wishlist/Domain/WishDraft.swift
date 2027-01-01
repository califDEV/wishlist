import Foundation

/// То, что сейчас введено в форме. Превращается в `Wish` только после проверки.
struct WishDraft: Equatable, Sendable {
    struct Link: Identifiable, Equatable, Sendable {
        let id = UUID()
        var text = ""
    }

    struct Photo: Identifiable, Equatable, Sendable {
        let id: UUID
        /// `nil`, если фото уже лежит в хранилище.
        let newData: Data?
    }

    var ownerID: UUID
    var title = ""
    var priceText = ""
    var currency: Currency
    var links = [Link()]
    var photos: [Photo] = []
    var note = ""
    var isTopWish = false

    init(ownerID: UUID, currency: Currency) {
        self.ownerID = ownerID
        self.currency = currency
    }

    init(editing wish: Wish, defaultCurrency: Currency) {
        ownerID = wish.ownerID
        title = wish.title
        priceText = wish.price.map { PriceParser.editableText($0.amount) } ?? ""
        currency = wish.price?.currency ?? defaultCurrency
        links = wish.links.isEmpty ? [Link()] : wish.links.map { Link(text: $0.absoluteString) }
        photos = wish.imageIDs.map { Photo(id: $0, newData: nil) }
        note = wish.note
        isTopWish = wish.isTopWish
    }

    var hasTitle: Bool { !title.trimmed.isEmpty }

    enum Field: Hashable, Sendable {
        case title, price, link(Link.ID), note
    }

    /// Цена, если она введена правильно.
    var price: Money? {
        PriceParser.parse(priceText).map { Money(amount: $0, currency: currency) }
    }

    /// Ошибки в порядке полей на экране.
    var errors: [(field: Field, error: ValidationError)] {
        var errors: [(Field, ValidationError)] = []
        if !hasTitle { errors.append((.title, .emptyTitle)) }
        if !priceText.trimmed.isEmpty && price == nil { errors.append((.price, .invalidPrice)) }
        for link in links where !link.text.trimmed.isEmpty && LinkParser.parse(link.text) == nil {
            errors.append((.link(link.id), .invalidLink))
        }
        return errors
    }

    /// Собирает желание или объясняет, что исправить.
    func makeWish(replacing original: Wish? = nil, now: Date = .now) throws(ValidationError) -> Wish {
        if let first = errors.first { throw first.error }

        var urls: [URL] = []
        for url in links.compactMap({ LinkParser.parse($0.text) }) where !urls.contains(url) {
            urls.append(url)
        }

        return Wish(
            id: original?.id ?? UUID(),
            ownerID: ownerID,
            title: title.trimmed,
            note: note.trimmed,
            price: price,
            links: urls,
            imageIDs: photos.map(\.id),
            isTopWish: isTopWish,
            isFulfilled: original?.isFulfilled ?? false,
            createdAt: original?.createdAt ?? now,
            updatedAt: now
        )
    }

    enum ValidationError: LocalizedError, Equatable {
        case emptyTitle
        case invalidPrice
        case invalidLink

        var errorDescription: String? {
            switch self {
            case .emptyTitle: "Напишите, что хочется"
            case .invalidPrice: "Введите число, например 12990 или 499,50"
            case .invalidLink: "Не похоже на ссылку. Проверьте адрес"
            }
        }
    }
}

enum PriceParser {
    /// Понимает «12 990», «499,50» и «499.50».
    static func parse(_ text: String) -> Decimal? {
        let cleaned = text
            .filter { !$0.isWhitespace }
            .replacingOccurrences(of: ",", with: ".")
        guard cleaned.wholeMatch(of: /[0-9]{1,12}(\.[0-9]{1,2})?/) != nil else { return nil }
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func editableText(_ amount: Decimal) -> String {
        NSDecimalNumber(decimal: amount).stringValue.replacingOccurrences(of: ".", with: ",")
    }
}

enum LinkParser {
    /// Находит адрес даже внутри текста, который магазины добавляют при «Поделиться».
    static func parse(_ text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text),
                  let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            // Если схему не ввели, детектор подставляет http. Нам нужен https.
            if !text[range].lowercased().hasPrefix("http") {
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                components?.scheme = "https"
                return components?.url ?? url
            }
            return url
        }
        return nil
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
