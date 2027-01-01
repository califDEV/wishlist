import Foundation
import Observation
import os

/// Куда синхронизация отдаёт то, что пришло с сервера.
@MainActor
protocol SyncDelegate: AnyObject {
    /// Пара этого аккаунта. `nil` — пары нет: не создана, удалена или аккаунт отвязали.
    func syncDidLoad(space: RemoteSpace?, user: UUID) async
    /// `isFirstLoad` — первая загрузка на этом телефоне: уведомлять о «новом» не нужно.
    func syncDidLoad(wishes: [Wish], isFirstLoad: Bool) async
    func syncDidLoad(events: [CoupleEvent], isFirstLoad: Bool) async
    func syncDidLoad(messages: [ChatMessage], isFirstLoad: Bool) async
    func syncPartnerIsTyping(_ member: UUID)
}

/// Синхронизация с сервером.
///
/// Любое изменение сначала сохраняется на телефоне и встаёт в очередь. Очередь лежит в файле,
/// поэтому без сети ничего не теряется, а после её появления уходит по порядку.
/// Идентификаторы создаёт телефон, так что повторная отправка не даёт дубликатов.
/// Чужие изменения приходят по живому каналу, а если он недоступен — регулярным опросом.
@MainActor
@Observable
final class SyncEngine {
    enum Status: Equatable {
        case off
        case syncing
        case upToDate
        /// Нет связи: изменения ждут в очереди.
        case offline
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var pending: [PendingChange] = []
    /// Живой канал подключён: изменения приходят сразу.
    private(set) var isLive = false

    @ObservationIgnored weak var delegate: (any SyncDelegate)?
    /// Кого отмечать «в сети». `nil`, если человек это скрыл.
    @ObservationIgnored var presenceMember: UUID?

    @ObservationIgnored let api: SupabaseClient
    @ObservationIgnored private let cache: LocalCache
    @ObservationIgnored private let images: CachedImageStorage
    @ObservationIgnored private let realtime: RealtimeClient
    @ObservationIgnored private let log = Logger(subsystem: "com.wishlist.couple", category: "sync")

    @ObservationIgnored private var cursors: [String: Date] = [:]
    @ObservationIgnored private var couple: UUID?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private var usesRealtime = true
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var wantsAnotherPass = false
    @ObservationIgnored private var inFlight: UUID?
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(api: SupabaseClient, cache: LocalCache, images: CachedImageStorage) {
        self.api = api
        self.cache = cache
        self.images = images
        realtime = RealtimeClient(config: api.config) { try await api.accessToken() }
        realtime.onEvent = { [weak self] in self?.handle($0) }
    }

    /// Записи, которые ещё не дошли до сервера.
    var pendingIDs: Set<UUID> {
        Set(pending.compactMap(\.change.recordID))
    }

    func load() async {
        pending = (try? await cache.read(.outbox)) ?? []
        cursors = (try? await cache.read(.sync)) ?? [:]
    }

    // MARK: Запуск и остановка

    /// `polling: false` — без фонового опроса и живого канала: синхронизация идёт только по вызову `sync()`.
    func start(polling: Bool = true) {
        guard !isRunning else { return }
        isRunning = true
        usesRealtime = polling
        status = .syncing
        guard polling else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sync()
                await self.reportPresence()
                // С живым каналом опрос нужен только для подстраховки.
                try? await Task.sleep(for: .seconds(self.isLive ? 60 : 15))
            }
        }
    }

    func stop() {
        isRunning = false
        loop?.cancel()
        loop = nil
        soon?.cancel()
        realtime.disconnect()
        isLive = false
        status = .off
    }

    /// Забывает всё, что относилось к паре: очередь и отметки о загруженном.
    func reset() async {
        pending = []
        cursors = [:]
        couple = nil
        realtime.disconnect()
        isLive = false
        await images.setDownload(nil)
        await cache.remove([.outbox, .sync])
    }

    // MARK: Очередь

    /// Возвращается, когда изменение записано в файл очереди: после этого оно не потеряется,
    /// даже если приложение закроют в следующую секунду.
    func enqueue(_ change: Change, couple: UUID) async {
        // Более свежая версия той же записи заменяет ту, что ещё не ушла.
        if let key = change.mergeKey,
           let index = pending.lastIndex(where: { $0.change.mergeKey == key && $0.coupleID == couple && $0.id != inFlight }) {
            pending[index].change = change
        } else {
            pending.append(PendingChange(coupleID: couple, change: change))
        }
        savePending()
        await saving?.value
        syncSoon()
    }

    func syncSoon() {
        guard isRunning else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Отправляет очередь и забирает новое. Возвращается, когда всё сделано.
    func sync() async {
        guard isRunning else { return }
        if let running {
            // Уже идёт: просим ещё один проход, чтобы учесть свежие изменения, и ждём его.
            wantsAnotherPass = true
            await running.value
            return
        }
        let task = Task { await runPasses() }
        running = task
        await task.value
        running = nil
    }

    private func runPasses() async {
        repeat {
            wantsAnotherPass = false
            if status != .upToDate { status = .syncing }
            do {
                try await pass()
                status = .upToDate
            } catch {
                log.error("Синхронизация: \(String(describing: error), privacy: .public)")
                status = error.isOffline ? .offline : .failed(error.userMessage)
                return
            }
        } while wantsAnotherPass && isRunning
    }

    private func pass() async throws {
        guard let session = await api.session else { return }
        let hadSpaceChanges = pending.contains { $0.change.touchesSpace }

        guard let row = try await api.fetchSpace() else {
            couple = nil
            realtime.disconnect()
            await delegate?.syncDidLoad(space: nil, user: session.userID)
            return
        }
        let space = RemoteSpace(row)
        if couple != space.id {
            couple = space.id
            let api = api
            await images.setDownload { try await api.downloadImage(id: $0, couple: space.id) }
        }
        if usesRealtime { realtime.connect(couple: space.id) }
        // Пока свои правки пары в очереди, версия сервера устарела: примем её в следующий раз.
        if !hadSpaceChanges {
            await delegate?.syncDidLoad(space: space, user: session.userID)
        }

        try await push(to: space.id)
        try await pull(from: space.id)
    }

    private func push(to couple: UUID) async throws {
        while let next = pending.first {
            if next.coupleID == couple {
                inFlight = next.id
                defer { inFlight = nil }
                do {
                    try await send(next.change, couple: couple)
                } catch let error as APIError where error.isPermanent {
                    // Сервер отказал окончательно. Убираем из очереди, иначе она встанет навсегда.
                    log.error("Изменение отклонено: \(error.message, privacy: .public)")
                    resetCursors()
                }
            }
            pending.removeAll { $0.id == next.id }
            savePending()
        }
    }

    private func send(_ change: Change, couple: UUID) async throws {
        switch change {
        case .uploadImage(let id):
            guard let data = try? await images.local(id) else { return }
            try await api.uploadImage(data, id: id, couple: couple)
        case .deleteImages(let ids):
            try await api.deleteImages(ids, couple: couple)
        case .wish(let wish):
            try await api.upsert(WishRow(wish, couple: couple), into: "wishes")
        case .event(let event):
            try await api.upsert(EventRow(event, couple: couple), into: "events")
        case .message(let message):
            try await api.upsert(MessageRow(message, couple: couple), into: "messages", ignoreDuplicates: true)
        case .deleteMessage(let id):
            try await api.call("delete_message", ["p_id": id.serverText])
        case .editMessage(let id, let text):
            try await api.call("edit_message", ["p_id": id.serverText, "p_text": text])
        case .react(let id, let reaction):
            try await api.call("react_message", ["p_id": id.serverText, "p_reaction": reaction])
        case .couple(let startedOn, let photoID):
            try await api.update("couples", id: couple, fields: CouplePatch(startedOn: startedOn, photoId: photoID))
        case .member(let person):
            try await api.update("members", id: person.id, fields: MemberPatch(
                name: person.name, sharesLastSeen: person.sharesLastSeen, sharesReadReceipts: person.sharesReadReceipts,
                avatarId: person.isConnected ? person.avatarID : nil
            ))
        }
    }

    // MARK: Загрузка

    private func pull(from couple: UUID) async throws {
        let wishes: [WishRow] = try await changes(in: "wishes", couple: couple)
        if let (rows, isFirstLoad) = accept(wishes, table: "wishes", id: \.id, updatedAt: \.updatedAt) {
            await delegate?.syncDidLoad(wishes: rows.map(\.wish), isFirstLoad: isFirstLoad)
        }
        let events: [EventRow] = try await changes(in: "events", couple: couple)
        if let (rows, isFirstLoad) = accept(events, table: "events", id: \.id, updatedAt: \.updatedAt) {
            await delegate?.syncDidLoad(events: rows.map(\.event), isFirstLoad: isFirstLoad)
        }
        let messages: [MessageRow] = try await changes(in: "messages", couple: couple)
        if let (rows, isFirstLoad) = accept(messages, table: "messages", id: \.id, updatedAt: \.updatedAt) {
            await delegate?.syncDidLoad(messages: rows.map(\.message), isFirstLoad: isFirstLoad)
        }
        let cursors = cursors
        try? await cache.write(cursors, to: .sync)
    }

    private func changes<Row: Decodable & Sendable>(in table: String, couple: UUID) async throws -> [Row] {
        // Запас в несколько секунд: запись, которая сохранялась в базе чуть дольше соседних, не потеряется.
        try await api.changes(in: table, couple: couple, since: cursors[table].map { $0.addingTimeInterval(-5) })
    }

    /// Запоминает, докуда загружено, и отдаёт строки, которые можно применить.
    private func accept<Row>(
        _ rows: [Row], table: String, id: KeyPath<Row, UUID>, updatedAt: KeyPath<Row, Date>
    ) -> (rows: [Row], isFirstLoad: Bool)? {
        let isFirstLoad = cursors[table] == nil
        let latest = rows.map { $0[keyPath: updatedAt] }.max() ?? .distantPast
        cursors[table] = max(latest, cursors[table] ?? Date(timeIntervalSince1970: 0))
        // То, что ждёт отправки, новее серверной версии.
        let waiting = pendingIDs
        let fresh = rows.filter { !waiting.contains($0[keyPath: id]) }
        return fresh.isEmpty ? nil : (fresh, isFirstLoad)
    }

    /// В следующий раз загрузить всё заново: локальная копия могла разойтись с сервером.
    private func resetCursors() {
        cursors = [:]
        wantsAnotherPass = true
    }

    // MARK: Чат и присутствие

    func markDelivered() {
        Task { _ = try? await api.call("mark_delivered") }
    }

    /// То же, но с ожиданием ответа: в фоне приложение могут заморозить раньше, чем запрос уйдёт.
    func confirmDelivery() async {
        _ = try? await api.call("mark_delivered")
    }

    /// Самое свежее из загруженного. Всё, что новее, — новость.
    var newestRecord: Date? {
        [cursors["wishes"], cursors["events"]].compactMap { $0 }.max()
    }

    func markRead() {
        Task { _ = try? await api.call("mark_read") }
    }

    func sendTyping(from member: UUID) {
        realtime.broadcast("typing", member: member)
    }

    /// Просит второй телефон забрать изменения прямо сейчас.
    func nudgePartner(from member: UUID) {
        realtime.broadcast("refresh", member: member)
    }

    private func reportPresence() async {
        guard let presenceMember, couple != nil, status == .upToDate else { return }
        try? await api.update("members", id: presenceMember, fields: ["last_seen_at": ServerJSON.timestamp(.now)])
    }

    private func handle(_ event: RealtimeClient.Event) {
        switch event {
        case .connected(let isConnected):
            isLive = isConnected
            if isConnected { syncSoon() }
        case .changed:
            syncSoon()
        case .typing(let member):
            delegate?.syncPartnerIsTyping(member)
        }
    }

    /// Записи идут строго по очереди: старая версия файла не затрёт новую.
    private func savePending() {
        let pending = pending
        saving = Task { [saving, cache] in
            await saving?.value
            try? await cache.write(pending, to: .outbox)
        }
    }
}
