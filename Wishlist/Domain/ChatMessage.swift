import Foundation

/// Сообщение в чате двоих.
struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    enum Status: Sendable {
        /// Ещё на телефоне: ждёт сети.
        case sending
        /// Сервер принял.
        case sent
        /// Дошло до телефона партнёра.
        case delivered
        case read
    }

    let id: UUID
    /// `Person.id` отправителя.
    let senderID: UUID
    var text: String
    var imageID: UUID?
    /// Сообщение, на которое это отвечает.
    var replyToID: UUID?
    /// До отправки — время телефона, после — время сервера: порядок одинаков у обоих.
    var createdAt: Date
    var deliveredAt: Date?
    var readAt: Date?
    var deletedAt: Date?
    /// Отправитель исправил текст.
    var editedAt: Date?
    /// Реакция получателя: один эмодзи.
    var reaction: String?

    /// Несколько эмодзи без текста: показываются крупно, без пузырька.
    var isEmojiOnly: Bool {
        imageID == nil && !text.isEmpty && text.count <= 3 && text.allSatisfy { character in
            character.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.properties.isEmojiModifier }
        }
    }

    /// Короткое описание для ответа, уведомления и главной.
    var preview: String {
        imageID != nil && text.isEmpty ? "Фотография" : text
    }
}
