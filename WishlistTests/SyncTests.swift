import Foundation
import Testing
@testable import Wishlist

/// Один «телефон»: своя папка с данными, свой аккаунт, свои хранилища.
@MainActor
final class Device: SyncDelegate {
    let user: UUID
    let api: SupabaseClient
    let polling: Bool
    let directory = URL.temporaryDirectory.appending(path: "wishlist-sync-\(UUID().uuidString)")
    private(set) var dependencies: AppDependencies
    private(set) var wishlist: WishlistStore
    private(set) var events: EventStore
    private(set) var chat: ChatStore
    private(set) var wasDetached = false
    private(set) var newWishNotifications: [String] = []
    private(set) var typingSignals = 0

    var sync: SyncEngine { dependencies.sync! }

    /// `polling: true` — как в приложении: с живым каналом и фоновым опросом.
    init(api: SupabaseClient, user: UUID, polling: Bool = false) async {
        self.api = api
        self.user = user
        self.polling = polling
        (dependencies, wishlist, events, chat) = Self.make(directory: directory, api: api)
        await boot()
    }

    /// Телефон, который ходит в сервер из памяти.
    static func fake() async -> Device {
        let user = UUID()
        let session = AuthSession(
            accessToken: "user-\(user.serverText)", refreshToken: "", expiresAt: .distantFuture, userID: user, email: ""
        )
        let api = SupabaseClient(
            config: ServerConfig(url: URL(string: "https://fake.test")!, anonKey: "anon"),
            sessionStore: .fixed(session), protocols: [FakeServer.self]
        )
        return await Device(api: api, user: user)
    }

    /// Приложение закрыли и открыли заново: всё читается с диска.
    func restart() async {
        sync.stop()
        (dependencies, wishlist, events, chat) = Self.make(directory: directory, api: api)
        await boot()
    }

    func stop() {
        sync.stop()
    }

    private func boot() async {
        wishlist.onPartnerAddedWish = { [weak self] in self?.newWishNotifications.append($0.title) }
        await wishlist.load()
        await events.load()
        await chat.load()
        await sync.load()
        sync.delegate = self
        sync.start(polling: polling)
    }

    private static func make(directory: URL, api: SupabaseClient) -> (AppDependencies, WishlistStore, EventStore, ChatStore) {
        let local = AppDependencies.local(directory: directory)
        let dependencies = AppDependencies(
            cache: local.cache, images: local.images,
            sync: SyncEngine(api: api, cache: local.cache, images: local.images)
        )
        let wishlist = WishlistStore(dependencies: dependencies)
        return (
            dependencies, wishlist,
            EventStore(dependencies: dependencies) { wishlist.couple },
            ChatStore(dependencies: dependencies) { wishlist.couple }
        )
    }

    // То же, что делает AppModel.

    func createCouple(myName: String, partnerName: String, startedOn: Day? = nil) async throws {
        let couple = wishlist.couple
        try await sync.api.call("create_couple", [
            "p_couple": couple.id.serverText, "p_me": couple.me.id.serverText, "p_partner": couple.partner.id.serverText,
            "p_my_name": myName, "p_partner_name": partnerName, "p_my_role": "teal",
        ])
        try await wishlist.becomeShared(myName: myName, partnerName: partnerName, myRole: .teal, startedOn: startedOn, user: user)
        await events.shareEverything()
        await sync.sync()
    }

    func join(_ couple: UUID, name: String) async throws {
        try await sync.api.call("join_couple", ["p_code": couple.serverText, "p_name": name])
        await sync.sync()
    }

    func addWish(_ title: String, photo: Data? = nil) async throws {
        var draft = WishDraft(ownerID: wishlist.couple.me.id, currency: .rub)
        draft.title = title
        draft.priceText = "1 499,50"
        if let photo { draft.photos = [.init(id: UUID(), newData: photo)] }
        try await wishlist.save(draft)
    }

    var titles: [String] { wishlist.wishes.map(\.title).sorted() }

    func syncDidLoad(space: RemoteSpace?, user: UUID) async {
        guard let space else {
            if wishlist.couple.isShared {
                wasDetached = true
                await sync.reset()
                await wishlist.resetToLocal()
                await events.reset()
                await chat.reset()
            }
            return
        }
        if let people = await wishlist.adopt(space, user: user) {
            await events.migrate(people: people)
        }
    }

    func syncDidLoad(wishes: [Wish], isFirstLoad: Bool) async { await wishlist.apply(wishes, isFirstLoad: isFirstLoad) }
    func syncDidLoad(events remote: [CoupleEvent], isFirstLoad: Bool) async { await events.apply(remote, isFirstLoad: isFirstLoad) }
    func syncDidLoad(messages: [ChatMessage], isFirstLoad: Bool) async { await chat.apply(messages, isFirstLoad: isFirstLoad) }
    func syncPartnerIsTyping(_ member: UUID) {
        typingSignals += 1
        chat.partnerIsTyping()
    }
}

/// Два телефона и сервер между ними. Тесты идут по очереди: сервер один на всех.
@MainActor
@Suite(.serialized)
struct SyncTests {
    init() {
        FakeServer.reset()
    }

    /// Пара из двух подключённых телефонов.
    private func pair() async throws -> (Device, Device) {
        let his = await Device.fake()
        let hers = await Device.fake()
        try await his.createCouple(myName: "Саша", partnerName: "Аня")
        try await hers.join(his.wishlist.couple.id, name: "Аня")
        await his.sync.sync()
        return (his, hers)
    }

    @Test func localWishesOfBothMoveIntoTheSharedCouple() async throws {
        let his = await Device.fake()
        let hers = await Device.fake()
        try await his.addWish("Наушники", photo: Data([1, 2, 3]))
        try await hers.addWish("Кольцо")

        try await his.createCouple(myName: "Саша", partnerName: "Аня", startedOn: Day(year: 2026, month: 1, day: 1))
        try await hers.join(his.wishlist.couple.id, name: "Аня")
        await his.sync.sync()

        #expect(his.titles == ["Кольцо", "Наушники"])
        #expect(hers.titles == ["Кольцо", "Наушники"])
        // Каждый видит себя как «я», а цвета у людей одинаковые на обоих телефонах.
        #expect(hers.wishlist.couple.me.name == "Аня")
        #expect(hers.wishlist.couple.me.role == .pink)
        #expect(his.wishlist.couple.partner.role == .pink)
        #expect(his.wishlist.couple.partner.isConnected)
        #expect(hers.wishlist.couple.startedOn == Day(year: 2026, month: 1, day: 1))
        // Желание осталось за своим владельцем, цена доехала без потерь.
        #expect(hers.wishlist.wishes(for: .pink, fulfilled: false).map(\.title) == ["Кольцо"])
        #expect(hers.wishlist.wishes(for: .teal, fulfilled: false).first?.price == Money(amount: Decimal(string: "1499.5")!, currency: .rub))
        // Фото загружено на сервер и открывается на втором телефоне.
        let photo = try #require(hers.wishlist.wishes(for: .teal, fulfilled: false).first?.imageIDs.first)
        #expect(try await hers.dependencies.images.data(for: photo) == Data([1, 2, 3]))
    }

    @Test func changesAndDeletionsReachThePartnerWithoutDuplicates() async throws {
        let (his, hers) = try await pair()

        try await his.addWish("Кофемашина")
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.titles == ["Кофемашина"])
        #expect(hers.newWishNotifications == ["Кофемашина"])

        let wish = try #require(hers.wishlist.wishes.first)
        try await hers.wishlist.setFulfilled(true, for: wish)
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.wishlist.wishes.first?.isFulfilled == true)

        // Повторные синхронизации ничего не плодят.
        for _ in 0..<3 {
            await his.sync.sync()
            await hers.sync.sync()
        }
        #expect(his.wishlist.wishes.count == 1)
        #expect(FakeServer.rows(in: "wishes").count == 1)

        try await his.wishlist.delete(try #require(his.wishlist.wishes.first))
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.wishlist.wishes.isEmpty)
    }

    @Test func offlineChangesWaitInTheQueueAndSurviveRestart() async throws {
        let (his, hers) = try await pair()

        FakeServer.setOffline(true)
        try await his.addWish("Палатка", photo: Data([9]))
        await his.chat.send(text: "Купил билеты")
        await his.sync.sync()
        #expect(his.sync.status == .offline)
        #expect(his.titles == ["Палатка"])
        #expect(his.chat.status(of: try #require(his.chat.messages.first)) == .sending)

        // Приложение закрыли без сети: очередь лежит в файле.
        await his.restart()
        #expect(his.sync.pending.count == 3)
        #expect(his.titles == ["Палатка"])

        FakeServer.setOffline(false)
        await his.sync.sync()
        await his.sync.sync()
        #expect(his.sync.pending.isEmpty)
        #expect(his.sync.status == .upToDate)

        await hers.sync.sync()
        #expect(hers.titles == ["Палатка"])
        #expect(hers.chat.messages.map(\.text) == ["Купил билеты"])
        #expect(FakeServer.rows(in: "messages").count == 1)
        #expect(FakeServer.fileCount == 1)
    }

    @Test func deletedWishDoesNotComeBackFromAStaleEdit() async throws {
        let (his, hers) = try await pair()
        try await his.addWish("Свитер")
        await his.sync.sync()
        await hers.sync.sync()

        // Она без сети отмечает желание подаренным, а он в это время его удаляет.
        FakeServer.setOffline(true)
        try await hers.wishlist.setFulfilled(true, for: try #require(hers.wishlist.wishes.first))
        await hers.sync.sync()
        FakeServer.setOffline(false)
        try await his.wishlist.delete(try #require(his.wishlist.wishes.first))
        await his.sync.sync()

        await hers.sync.sync()
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.wishlist.wishes.isEmpty)
        #expect(hers.wishlist.wishes.isEmpty)
    }

    @Test func chatDeliversReadsAndDeletes() async throws {
        let (his, hers) = try await pair()

        await his.chat.send(text: "Привет")
        #expect(his.chat.status(of: his.chat.messages[0]) == .sending)
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .sent)

        // Её телефон получил сообщение, но чат закрыт.
        await hers.sync.sync()
        #expect(hers.chat.messages.map(\.text) == ["Привет"])
        #expect(hers.chat.unreadCount == 1)
        try await Task.sleep(for: .milliseconds(200))
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .delivered)

        // Она открыла чат.
        hers.chat.isVisible = true
        #expect(hers.chat.unreadCount == 0)
        try await Task.sleep(for: .milliseconds(200))
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .read)

        await hers.chat.send(text: "Привет!")
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.chat.messages.map(\.text) == ["Привет", "Привет!"])
        #expect(his.chat.isMine(his.chat.messages[1]) == false)

        // Он удаляет своё сообщение: оно исчезает у обоих, а на сервере стирается текст.
        await his.chat.delete(his.chat.messages[0])
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.chat.messages.map(\.text) == ["Привет!"])
        #expect(FakeServer.rows(in: "messages").contains { $0["text"] as? String == "Привет" } == false)
    }

    @Test func repliesEditsReactionsAndAvatarsAreShared() async throws {
        let (his, hers) = try await pair()

        await his.chat.send(text: "Пойдём в кино?")
        await his.sync.sync()
        await hers.sync.sync()
        let question = try #require(hers.chat.messages.first)

        // Она отвечает на сообщение и ставит реакцию.
        await hers.chat.send(text: "Да!", replyTo: question.id)
        await hers.chat.react(to: question, with: "❤️")
        #expect(hers.chat.messages[0].reaction == "❤️")
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.chat.messages.map(\.reaction) == ["❤️", nil])
        #expect(his.chat.messages[1].replyToID == question.id)

        // Свои сообщения реакцией не отметить. Чужие не исправить.
        await his.chat.react(to: his.chat.messages[0], with: "👍")
        await his.chat.edit(his.chat.messages[1], text: "Нет")
        #expect(his.chat.messages.map(\.text) == ["Пойдём в кино?", "Да!"])
        #expect(his.chat.messages[0].reaction == "❤️")

        // Он исправляет свой текст.
        await his.chat.edit(his.chat.messages[0], text: "Пойдём в кино в субботу?")
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.chat.messages[0].text == "Пойдём в кино в субботу?")
        #expect(hers.chat.messages[0].editedAt != nil)
        #expect(hers.chat.messages[0].reaction == "❤️")

        // Та же реакция второй раз убирает её.
        await hers.chat.react(to: hers.chat.messages[0], with: "❤️")
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.chat.messages[0].reaction == nil)

        // Аватарка видна партнёру, а потом убирается.
        try await his.wishlist.setAvatar(Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]))
        let avatar = try #require(his.wishlist.couple.me.avatarID)
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.wishlist.couple.partner.avatarID == avatar)
        try await his.wishlist.setAvatar(nil)
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.wishlist.couple.partner.avatarID == nil)
    }

    @Test func eventsAndCoupleSettingsAreShared() async throws {
        let (his, hers) = try await pair()

        try await his.wishlist.setStartedOn(Day(year: 2026, month: 1, day: 1))
        try await his.events.save(CoupleEvent(
            id: UUID(), kind: .birthday, title: "День рождения: Аня", note: "", day: Day(year: 2000, month: 5, day: 12),
            repeatsYearly: true, personID: his.wishlist.couple.partner.id, createdAt: .now, updatedAt: .now
        ))
        await his.sync.sync()
        await hers.sync.sync()

        #expect(hers.wishlist.couple.startedOn == Day(year: 2026, month: 1, day: 1))
        let event = try #require(hers.events.events.first)
        #expect(event.personID == hers.wishlist.couple.me.id)
        // В её списке два события: день рождения и годовщина из даты начала.
        #expect(hers.events.upcoming(from: Day(year: 2027, month: 1, day: 2)).map(\.event.kind) == [.birthday, .relationshipStart])

        try await hers.events.delete(event)
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.events.events.isEmpty)
    }

    @Test func removedPartnerLosesAccessAndLocalCopy() async throws {
        let (his, hers) = try await pair()
        try await his.addWish("Секрет")
        await his.chat.send(text: "Только для нас")
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.titles == ["Секрет"])

        try await his.sync.api.call("remove_partner")
        await his.sync.sync()
        await hers.sync.sync()

        #expect(hers.wasDetached)
        #expect(hers.wishlist.wishes.isEmpty)
        #expect(hers.chat.messages.isEmpty)
        #expect(hers.wishlist.couple.isShared == false)
        // У него всё на месте, а место партнёра свободно для нового приглашения.
        #expect(his.titles == ["Секрет"])
        #expect(his.wishlist.couple.partner.isConnected == false)

        // Посторонний аккаунт не видит ничего.
        let stranger = await Device.fake()
        await stranger.sync.sync()
        #expect(stranger.wishlist.wishes.isEmpty)
        let rows: [WishRow] = try await stranger.sync.api.changes(in: "wishes", couple: his.wishlist.couple.id, since: nil)
        #expect(rows.isEmpty)
    }
}
