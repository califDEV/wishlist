import Foundation
import Observation
import SwiftUI
import UIKit

/// Всё приложение целиком: данные, аккаунт и связь с сервером.
/// Создаётся один раз и передаётся экранам через окружение.
@MainActor
@Observable
final class AppModel: SyncDelegate {
    enum Tab: String, Hashable {
        case home, chat, wishes, dates
    }

    /// Насколько телефон связан с партнёром.
    enum Link: Equatable {
        /// Сервер не указан в `Server.swift`: данные живут только на телефоне.
        case serverOff
        case signedOut
        /// Вошли и проверяем, есть ли у аккаунта пара.
        case checking
        case noCouple
        /// Пара создана, партнёр ещё не ввёл код.
        case waitingForPartner
        case connected
    }

    /// Одно на процесс: его открывает и экран, и система, когда будит приложение в фоне.
    static let shared = AppModel()

    var tab = Tab.home
    /// Сегодняшний день. Меняется в полночь, и счётчики на экранах пересчитываются сами.
    private(set) var today = Day.today()
    var session: AuthSession?
    /// Сообщение, которое нужно показать человеку: например, что пару отвязали.
    var notice: String?

    let wishlist: WishlistStore
    let events: EventStore
    let chat: ChatStore
    let images: ImageLoader
    let sync: SyncEngine?

    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored let listener = BackgroundListener()
    @ObservationIgnored let dependencies: AppDependencies
    private var hasLoadedSpace = false
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var sessionWatch: Task<Void, Never>?

    init(dependencies: AppDependencies = .live()) {
        self.dependencies = dependencies
        sync = dependencies.sync
        let wishlist = WishlistStore(dependencies: dependencies)
        self.wishlist = wishlist
        events = EventStore(dependencies: dependencies) { wishlist.couple }
        chat = ChatStore(dependencies: dependencies) { wishlist.couple }
        images = ImageLoader(storage: dependencies.images)
        wire()
    }

    var link: Link {
        guard sync != nil else { return .serverOff }
        guard session != nil else { return .signedOut }
        if wishlist.couple.isShared {
            return wishlist.couple.partner.isConnected ? .connected : .waitingForPartner
        }
        return hasLoadedSpace ? .noCouple : .checking
    }

    var api: SupabaseClient? { sync?.api }

    // MARK: Запуск

    func start() async {
        if let starting { return await starting.value }
        let task = Task { await loadEverything() }
        starting = task
        await task.value
    }

    private func loadEverything() async {
        await wishlist.load()
        await events.load()
        await chat.load()
        await rescheduleDates()

        guard let sync else { return }
        await sync.load()
        session = await sync.api.session
        if session != nil {
            sync.start()
        } else {
            // Вопрос о локальной сети появится сразу, а не посреди входа.
            Task { try? await sync.api.checkConnection() }
        }

        sessionWatch = Task { [weak self] in
            for await session in sync.api.sessionChanges {
                self?.sessionChanged(session)
            }
        }
    }

    /// Приложение вернулось на экран или ушло с него.
    func setActive(_ isActive: Bool) {
        self.isActive = isActive
        updatePresence()
        if isActive {
            refreshToday()
            notifier.setBadge(chat.unreadCount)
        }
        guard session != nil else { return }
        if isActive {
            sync?.start()
            sync?.syncSoon()
        } else {
            keepRunningBriefly()
        }
        Task { await listener.arm() }
    }

    /// Свёрнутое приложение iOS замораживает через несколько секунд. Просим ещё полминуты:
    /// за это время дойдут ответы на только что отправленное.
    private func keepRunningBriefly() {
        guard extraTime == .invalid else { return }
        extraTime = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endExtraTime() }
        Task {
            try? await Task.sleep(for: .seconds(25))
            endExtraTime()
        }
    }

    private func endExtraTime() {
        guard extraTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    /// Система разбудила приложение в фоне: забираем новое и показываем уведомления.
    func backgroundRefresh() async {
        await start()
        guard session != nil, let sync else { return }
        sync.start()
        await sync.sync()
        await sync.confirmDelivery()
    }

    private func refreshToday() {
        guard today != .today() else { return }
        today = .today()
        Task { await rescheduleDates() }
    }

    private func wire() {
        sync?.delegate = self
        listener.onNews = { [weak self] in await self?.backgroundRefresh() }
        listener.makeRequest = { [weak self] in
            guard let self, session != nil, wishlist.couple.isShared, let sync else { return nil }
            return try? await sync.api.waitRequest(since: sync.newestRecord)
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshToday() }
        }
        notifier.onOpen = { [weak self] in
            if let tab = Tab(rawValue: $0) { self?.tab = tab }
        }
        wishlist.onCoupleChanged = { [weak self] in
            self?.updatePresence()
            Task { await self?.rescheduleDates() }
        }
        events.onChange = { [weak self] in
            Task { await self?.rescheduleDates() }
        }
        wishlist.onPartnerAddedWish = { [weak self] wish in
            guard let self else { return }
            let owner = wishlist.couple.person(id: wish.ownerID)?.name ?? ""
            notifier.post(.wishes, id: "wish-\(wish.id)", title: "Новое желание: \(owner)", body: wish.title, tab: Tab.wishes.rawValue)
        }
        events.onPartnerChangedEvent = { [weak self] event in
            self?.notifier.post(
                .events, id: "event-\(event.id)", title: "Дата обновлена: \(event.title)",
                body: event.day.longText, tab: Tab.dates.rawValue
            )
        }
        chat.onIncoming = { [weak self] message in
            guard let self else { return }
            notifier.post(
                .messages, id: "message-\(message.id)", title: wishlist.couple.partner.name,
                body: message.imageID == nil ? message.text : "Фотография", tab: Tab.chat.rawValue
            )
            notifier.setBadge(chat.unreadCount)
        }
    }

    func rescheduleDates() async {
        let upcoming = events.upcoming()
        // Напоминать есть о чём: спрашиваем разрешение. Система задаёт этот вопрос один раз.
        if !upcoming.isEmpty { await notifier.requestPermission() }
        await notifier.schedule(upcoming)
    }

    private func updatePresence() {
        let me = wishlist.couple.me
        sync?.presenceMember = isActive && wishlist.couple.isShared && me.sharesLastSeen ? me.id : nil
    }

    private func sessionChanged(_ new: AuthSession?) {
        let wasSignedIn = session != nil
        session = new
        // Сервер отозвал вход (например, после долгого перерыва). Данные остаются: после входа всё продолжится.
        if new == nil, wasSignedIn {
            sync?.stop()
            notice = "Вход в аккаунт устарел. Войдите заново, чтобы продолжить синхронизацию."
        }
    }

    // MARK: SyncDelegate

    func syncDidLoad(space: RemoteSpace?, user: UUID) async {
        hasLoadedSpace = true
        guard let space else {
            if wishlist.couple.isShared {
                await forgetSharedData()
                notice = "Эта пара больше не связана с вашим аккаунтом. Общие данные убраны с телефона."
            }
            return
        }
        // На телефоне осталась копия другой пары: переносить её в эту нельзя.
        if wishlist.couple.isShared, wishlist.couple.id != space.id {
            await forgetSharedData()
        }
        if let people = await wishlist.adopt(space, user: user) {
            await events.migrate(people: people)
            await listener.arm()
        }
    }

    func syncDidLoad(wishes: [Wish], isFirstLoad: Bool) async {
        await wishlist.apply(wishes, isFirstLoad: isFirstLoad)
    }

    func syncDidLoad(events remote: [CoupleEvent], isFirstLoad: Bool) async {
        await events.apply(remote, isFirstLoad: isFirstLoad)
    }

    func syncDidLoad(messages: [ChatMessage], isFirstLoad: Bool) async {
        await chat.apply(messages, isFirstLoad: isFirstLoad)
    }

    func syncPartnerIsTyping(_ member: UUID) {
        if member == wishlist.couple.partner.id { chat.partnerIsTyping() }
    }

    /// Убирает с телефона всё, что принадлежало паре. На сервере данные остаются.
    func forgetSharedData() async {
        await listener.disarm()
        await sync?.reset()
        await wishlist.resetToLocal()
        await events.reset()
        await chat.reset()
        await dependencies.images.deleteAll()
        notifier.setBadge(0)
    }

    func markSpaceUnknown() {
        hasLoadedSpace = false
    }

    func markSpaceKnown() {
        hasLoadedSpace = true
    }
}
