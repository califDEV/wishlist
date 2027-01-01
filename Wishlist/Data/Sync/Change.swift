import Foundation

/// Изменение, которое нужно донести до сервера.
enum Change: Codable, Sendable {
    case uploadImage(UUID)
    case deleteImages([UUID])
    /// Желание целиком. Удаление — то же желание с отметкой `deletedAt`.
    case wish(Wish)
    case event(CoupleEvent)
    case message(ChatMessage)
    case deleteMessage(UUID)
    case editMessage(UUID, text: String)
    /// Реакция на сообщение партнёра. `nil` убирает её.
    case react(UUID, reaction: String?)
    case couple(startedOn: Day?, photoID: UUID?)
    case member(Person)

    /// Запись, которую меняет это изменение. Пока оно в очереди, версия с сервера не затирает локальную.
    var recordID: UUID? {
        switch self {
        case .wish(let wish): wish.id
        case .event(let event): event.id
        case .message(let message): message.id
        case .deleteMessage(let id), .editMessage(let id, _), .react(let id, _): id
        case .member(let person): person.id
        case .uploadImage, .deleteImages, .couple: nil
        }
    }

    /// Два изменения с одним ключом сливаются: на сервер уходит только последнее.
    var mergeKey: String? {
        switch self {
        case .wish(let wish): "wish-\(wish.id)"
        case .event(let event): "event-\(event.id)"
        case .member(let person): "member-\(person.id)"
        case .couple: "couple"
        case .editMessage(let id, _): "edit-\(id)"
        case .react(let id, _): "react-\(id)"
        case .uploadImage, .deleteImages, .message, .deleteMessage: nil
        }
    }

    var touchesSpace: Bool {
        switch self {
        case .couple, .member: true
        default: false
        }
    }
}

/// Изменение в очереди на отправку. Очередь лежит в файле и переживает перезапуск.
struct PendingChange: Codable, Identifiable, Sendable {
    var id = UUID()
    let coupleID: UUID
    var change: Change
}
