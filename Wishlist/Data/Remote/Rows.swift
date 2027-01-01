import Foundation

// Строки таблиц сервера. Имена полей повторяют колонки: `ownerId` — это `owner_id`.
// В `encode` пустые значения пишутся как `null`, иначе сервер оставил бы старое значение.

struct SpaceRow: Decodable, Sendable {
    let id: UUID
    let startedOn: Day?
    let photoId: UUID?
    let members: [MemberRow]
}

struct MemberRow: Decodable, Sendable {
    let id: UUID
    let userId: UUID?
    let name: String
    let role: Role
    let sharesLastSeen: Bool
    let sharesReadReceipts: Bool
    let lastSeenAt: Date?
    let avatarId: UUID?

    var person: Person {
        Person(
            id: id, name: name, role: role, userID: userId, avatarID: avatarId, lastSeenAt: lastSeenAt,
            sharesLastSeen: sharesLastSeen, sharesReadReceipts: sharesReadReceipts
        )
    }
}

/// Пара, как её знает сервер.
struct RemoteSpace: Sendable {
    let id: UUID
    let startedOn: Day?
    let photoID: UUID?
    let members: [Person]

    init(_ row: SpaceRow) {
        id = row.id
        startedOn = row.startedOn
        photoID = row.photoId
        members = row.members.map(\.person)
    }
}

struct WishRow: Codable, Sendable {
    let id: UUID
    let coupleId: UUID
    let ownerId: UUID
    let title: String
    let note: String
    let priceMinor: Int64?
    let priceCurrency: String?
    let links: [String]
    let imageIds: [UUID]
    let isTopWish: Bool
    let isFulfilled: Bool
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?

    init(_ wish: Wish, couple: UUID) {
        id = wish.id
        coupleId = couple
        ownerId = wish.ownerID
        title = wish.title
        note = wish.note
        // Цена хранится в копейках: дробные числа в JSON теряют точность.
        priceMinor = wish.price.map { Int64(truncating: ($0.amount * 100) as NSDecimalNumber) }
        priceCurrency = wish.price?.currency.rawValue
        links = wish.links.map(\.absoluteString)
        imageIds = wish.imageIDs
        isTopWish = wish.isTopWish
        isFulfilled = wish.isFulfilled
        createdAt = wish.createdAt
        updatedAt = wish.updatedAt
        deletedAt = wish.deletedAt
    }

    var wish: Wish {
        var price: Money?
        if let priceMinor, let currency = priceCurrency.flatMap(Currency.init(rawValue:)) {
            price = Money(amount: Decimal(priceMinor) / 100, currency: currency)
        }
        return Wish(
            id: id, ownerID: ownerId, title: title, note: note, price: price,
            links: links.compactMap(URL.init(string:)), imageIDs: imageIds,
            isTopWish: isTopWish, isFulfilled: isFulfilled,
            createdAt: createdAt, updatedAt: updatedAt, deletedAt: deletedAt
        )
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(coupleId, forKey: .coupleId)
        try container.encode(ownerId, forKey: .ownerId)
        try container.encode(title, forKey: .title)
        try container.encode(note, forKey: .note)
        try container.encode(priceMinor, forKey: .priceMinor)
        try container.encode(priceCurrency, forKey: .priceCurrency)
        try container.encode(links, forKey: .links)
        try container.encode(imageIds, forKey: .imageIds)
        try container.encode(isTopWish, forKey: .isTopWish)
        try container.encode(isFulfilled, forKey: .isFulfilled)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(deletedAt, forKey: .deletedAt)
    }
}

struct EventRow: Codable, Sendable {
    let id: UUID
    let coupleId: UUID
    let kind: CoupleEvent.Kind
    let title: String
    let note: String
    let day: Day
    let repeatsYearly: Bool
    let personId: UUID?
    let imageId: UUID?
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?

    init(_ event: CoupleEvent, couple: UUID) {
        id = event.id
        coupleId = couple
        kind = event.kind
        title = event.title
        note = event.note
        day = event.day
        repeatsYearly = event.repeatsYearly
        personId = event.personID
        imageId = event.imageID
        createdAt = event.createdAt
        updatedAt = event.updatedAt
        deletedAt = event.deletedAt
    }

    var event: CoupleEvent {
        CoupleEvent(
            id: id, kind: kind, title: title, note: note, day: day, repeatsYearly: repeatsYearly,
            personID: personId, imageID: imageId, createdAt: createdAt, updatedAt: updatedAt, deletedAt: deletedAt
        )
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(coupleId, forKey: .coupleId)
        try container.encode(kind, forKey: .kind)
        try container.encode(title, forKey: .title)
        try container.encode(note, forKey: .note)
        try container.encode(day, forKey: .day)
        try container.encode(repeatsYearly, forKey: .repeatsYearly)
        try container.encode(personId, forKey: .personId)
        try container.encode(imageId, forKey: .imageId)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(deletedAt, forKey: .deletedAt)
    }
}

struct MessageRow: Codable, Sendable {
    let id: UUID
    let coupleId: UUID
    let senderId: UUID
    let text: String
    let imageId: UUID?
    let replyToId: UUID?
    let createdAt: Date
    let updatedAt: Date
    let deliveredAt: Date?
    let readAt: Date?
    let deletedAt: Date?
    let editedAt: Date?
    let reaction: String?

    init(_ message: ChatMessage, couple: UUID) {
        id = message.id
        coupleId = couple
        senderId = message.senderID
        text = message.text
        imageId = message.imageID
        replyToId = message.replyToID
        createdAt = message.createdAt
        updatedAt = message.createdAt
        deliveredAt = nil
        readAt = nil
        deletedAt = nil
        editedAt = nil
        reaction = nil
    }

    var message: ChatMessage {
        ChatMessage(
            id: id, senderID: senderId, text: text, imageID: imageId, replyToID: replyToId, createdAt: createdAt,
            deliveredAt: deliveredAt, readAt: readAt, deletedAt: deletedAt, editedAt: editedAt, reaction: reaction
        )
    }

    /// Уходит только то, что пишет отправитель. Время и статусы ставит сервер.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(coupleId, forKey: .coupleId)
        try container.encode(senderId, forKey: .senderId)
        try container.encode(text, forKey: .text)
        try container.encode(imageId, forKey: .imageId)
        try container.encodeIfPresent(replyToId, forKey: .replyToId)
    }
}

struct CouplePatch: Encodable, Sendable {
    let startedOn: Day?
    let photoId: UUID?

    enum CodingKeys: CodingKey { case startedOn, photoId }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startedOn, forKey: .startedOn)
        try container.encode(photoId, forKey: .photoId)
    }
}

struct MemberPatch: Encodable, Sendable {
    let name: String
    let sharesLastSeen: Bool
    let sharesReadReceipts: Bool
    let avatarId: UUID?

    enum CodingKeys: CodingKey { case name, sharesLastSeen, sharesReadReceipts, avatarId }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(sharesLastSeen, forKey: .sharesLastSeen)
        try container.encode(sharesReadReceipts, forKey: .sharesReadReceipts)
        try container.encode(avatarId, forKey: .avatarId)
    }
}
