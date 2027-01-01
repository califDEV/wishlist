import Foundation
import Observation

/// Чат двоих. История лежит на телефоне, новые сообщения приходят с сервера.
@MainActor
@Observable
final class ChatStore {
    /// По времени, старые первыми.
    private(set) var messages: [ChatMessage] = []
    private(set) var isPartnerTyping = false
    /// Время последнего сообщения, которое человек видел на экране чата.
    private(set) var seenUpTo = Date.distantPast

    /// Чат сейчас открыт: входящие сразу считаются прочитанными.
    var isVisible = false {
        didSet { if isVisible { markSeen() } }
    }

    /// Пришло сообщение, а чат закрыт.
    @ObservationIgnored var onIncoming: (ChatMessage) -> Void = { _ in }

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let couple: () -> Couple
    @ObservationIgnored private var typingTimeout: Task<Void, Never>?
    @ObservationIgnored private var lastTypingSent = Date.distantPast

    init(dependencies: AppDependencies, couple: @escaping () -> Couple) {
        self.dependencies = dependencies
        self.couple = couple
    }

    func load() async {
        messages = (try? await dependencies.cache.read(.messages)) ?? []
        seenUpTo = (try? await dependencies.cache.read(.chat)) ?? .distantPast
    }

    var unreadCount: Int {
        let me = couple().me.id
        return messages.count { $0.senderID != me && $0.createdAt > seenUpTo }
    }

    func isMine(_ message: ChatMessage) -> Bool {
        message.senderID == couple().me.id
    }

    func status(of message: ChatMessage) -> ChatMessage.Status {
        if dependencies.sync?.pendingIDs.contains(message.id) ?? true { return .sending }
        if message.readAt != nil { return .read }
        return message.deliveredAt != nil ? .delivered : .sent
    }

    // MARK: Отправка

    func send(text: String, replyTo: UUID? = nil) async {
        let text = text.trimmed
        guard !text.isEmpty else { return }
        await send(ChatMessage(
            id: UUID(), senderID: couple().me.id, text: String(text.prefix(4000)), replyToID: replyTo, createdAt: .now
        ))
    }

    func message(id: UUID?) -> ChatMessage? {
        id.flatMap { id in messages.first { $0.id == id } }
    }

    /// Исправляет текст своего сообщения.
    func edit(_ message: ChatMessage, text: String) async {
        let text = String(text.trimmed.prefix(4000))
        guard isMine(message), !text.isEmpty, text != message.text,
              let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].text = text
        messages[index].editedAt = .now
        await share(.editMessage(message.id, text: text))
        await save()
    }

    /// Ставит реакцию на сообщение партнёра. Та же реакция второй раз убирает её.
    func react(to message: ChatMessage, with reaction: String) async {
        guard !isMine(message), let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let updated = messages[index].reaction == reaction ? nil : reaction
        messages[index].reaction = updated
        await share(.react(message.id, reaction: updated))
        await save()
    }

    func send(photo: Data) async {
        let id = UUID()
        do {
            try await dependencies.images.save(photo, id: id)
        } catch {
            return
        }
        await share(.uploadImage(id))
        await send(ChatMessage(id: UUID(), senderID: couple().me.id, text: "", imageID: id, createdAt: .now))
    }

    private func send(_ message: ChatMessage) async {
        messages.append(message)
        await share(.message(message))
        await save()
    }

    /// Удаляет своё сообщение у обоих.
    func delete(_ message: ChatMessage) async {
        guard isMine(message) else { return }
        messages.removeAll { $0.id == message.id }
        await share(.deleteMessage(message.id))
        if let id = message.imageID {
            try? await dependencies.images.delete(id: id)
            await share(.deleteImages([id]))
        }
        await save()
    }

    /// Человек набирает текст. Партнёру уходит сигнал не чаще раза в две секунды.
    func userIsTyping() {
        guard Date.now.timeIntervalSince(lastTypingSent) > 2 else { return }
        lastTypingSent = .now
        dependencies.sync?.sendTyping(from: couple().me.id)
    }

    // MARK: Входящее

    func apply(_ remote: [ChatMessage], isFirstLoad: Bool) async {
        let me = couple().me.id
        var incoming: [ChatMessage] = []
        for message in remote {
            let index = messages.firstIndex { $0.id == message.id }
            if message.deletedAt != nil {
                guard let index else { continue }
                if let id = messages[index].imageID { try? await dependencies.images.delete(id: id) }
                messages.remove(at: index)
            } else if let index {
                messages[index] = message
            } else {
                messages.append(message)
                if message.senderID != me { incoming.append(message) }
            }
        }
        messages.sort { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }

        if !incoming.isEmpty { setPartnerTyping(false) }
        if messages.contains(where: { $0.senderID != me && $0.deliveredAt == nil }) {
            dependencies.sync?.markDelivered()
        }
        if isVisible {
            markSeen()
        } else if !isFirstLoad {
            incoming.forEach(onIncoming)
        }
        await save()
    }

    func partnerIsTyping() {
        setPartnerTyping(true)
    }

    func reset() async {
        messages = []
        seenUpTo = .distantPast
        setPartnerTyping(false)
        await dependencies.cache.remove([.messages, .chat])
    }

    // MARK: Внутреннее

    private func markSeen() {
        let me = couple().me.id
        // Сравниваем только со временем сервера: часы двух телефонов могут расходиться.
        if let latest = messages.last(where: { $0.senderID != me })?.createdAt, latest > seenUpTo {
            seenUpTo = latest
            let seenUpTo = seenUpTo
            Task { try? await dependencies.cache.write(seenUpTo, to: .chat) }
        }
        // Показывать ли партнёру «прочитано», решает сервер по настройке приватности.
        if couple().me.sharesReadReceipts, messages.contains(where: { $0.senderID != me && $0.readAt == nil }) {
            dependencies.sync?.markRead()
        }
    }

    private func setPartnerTyping(_ isTyping: Bool) {
        typingTimeout?.cancel()
        isPartnerTyping = isTyping
        guard isTyping else { return }
        // Сигнал повторяется, пока человек печатает. Замолчал — индикатор гаснет.
        typingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.isPartnerTyping = false
        }
    }

    private func share(_ change: Change) async {
        let couple = couple()
        guard couple.isShared else { return }
        await dependencies.sync?.enqueue(change, couple: couple.id)
    }

    private func save() async {
        try? await dependencies.cache.write(messages, to: .messages)
        let seenUpTo = seenUpTo
        try? await dependencies.cache.write(seenUpTo, to: .chat)
    }
}
