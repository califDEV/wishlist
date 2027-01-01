import Foundation
import Testing
@testable import Wishlist

/// Проверка на настоящем сервере: те же клиент, очередь и живой канал, что в приложении, и настоящая сеть.
/// Запускается, только если заданы адрес и ключ:
///   WISHLIST_LIVE_URL=http://127.0.0.1:8799 WISHLIST_LIVE_KEY=… swift test --filter LiveServerTests
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["WISHLIST_LIVE_URL"] != nil))
struct LiveServerTests {
    private let config = ServerConfig(
        url: URL(string: ProcessInfo.processInfo.environment["WISHLIST_LIVE_URL"] ?? "http://127.0.0.1")!,
        anonKey: ProcessInfo.processInfo.environment["WISHLIST_LIVE_KEY"] ?? ""
    )

    /// Новый аккаунт и «телефон», который в него вошёл.
    private func device(polling: Bool = false) async throws -> Device {
        let api = SupabaseClient(config: config, sessionStore: .fixed(nil))
        let email = "test-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        guard case .signedIn = try await api.signUp(email: email, password: "correct horse") else {
            throw CocoaError(.userCancelled)
        }
        // Вход по паролю тоже должен работать.
        try await api.signIn(email: email, password: "correct horse")
        return await Device(api: api, user: try #require(await api.session?.userID), polling: polling)
    }

    private struct Status: Decodable { let status: String }

    private func join(_ device: Device, code: String, name: String) async throws -> String {
        let reply = try await device.api.call("join_couple", ["p_code": code, "p_name": name], as: Status.self)
        await device.sync.sync()
        return reply.status
    }

    /// Ждёт, пока условие выполнится: изменения по живому каналу приходят не мгновенно.
    private func eventually(_ seconds: Double = 6, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while Date.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    @Test func wholeStoryOfTwoPhones() async throws {
        let his = try await device()
        let hers = try await device()
        let stranger = try await device()
        defer { [his, hers, stranger].forEach { $0.stop() } }

        try await his.addWish("Наушники", photo: Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]))
        try await hers.addWish("Кольцо")

        // Он создаёт пару и получает код.
        try await his.createCouple(myName: "Саша", partnerName: "Аня", startedOn: Day(year: 2026, month: 1, day: 1))
        let invite = try await his.api.call("create_invite", as: Invite.self)
        #expect(invite.code.count == 8)
        #expect(invite.expiresAt > .now.addingTimeInterval(23 * 3600))

        // Неверный код не подходит, а посторонний без кода не видит ничего.
        #expect(try await join(stranger, code: "AAAAAAAA", name: "Чужой") == "invalid")
        let foreign: [WishRow] = try await stranger.api.changes(in: "wishes", couple: his.wishlist.couple.id, since: nil)
        #expect(foreign.isEmpty)
        #expect(try await stranger.api.fetchSpace() == nil)
        await #expect(throws: (any Error).self) {
            try await stranger.api.downloadImage(id: his.wishlist.wishes[0].imageIDs[0], couple: his.wishlist.couple.id)
        }

        // Она видит, кто приглашает, и подключается. Код одноразовый.
        struct Preview: Decodable { let status: String; let inviterName: String?; let role: Role? }
        let preview = try await hers.api.call("preview_invite", ["p_code": invite.formatted.lowercased()], as: Preview.self)
        #expect(preview.status == "ok")
        #expect(preview.inviterName == "Саша")
        #expect(preview.role == .pink)
        #expect(try await join(hers, code: invite.code, name: "Аня") == "ok")
        #expect(try await join(stranger, code: invite.code, name: "Чужой") == "invalid")
        await his.sync.sync()

        #expect(his.titles == ["Кольцо", "Наушники"])
        #expect(hers.titles == ["Кольцо", "Наушники"])
        #expect(hers.wishlist.couple.me.role == .pink)
        #expect(his.wishlist.couple.partner.isConnected)
        #expect(hers.wishlist.couple.startedOn == Day(year: 2026, month: 1, day: 1))
        let photo = try #require(hers.wishlist.wishes(for: .teal, fulfilled: false).first?.imageIDs.first)
        #expect(try await hers.dependencies.images.data(for: photo).count == 7)
        #expect(hers.wishlist.wishes(for: .teal, fulfilled: false).first?.price == Money(amount: Decimal(string: "1499.5")!, currency: .rub))

        // Чат: отправлено → доставлено → прочитано, потом удаление у обоих.
        await his.chat.send(text: "Привет")
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .sent)
        await hers.sync.sync()
        #expect(hers.chat.unreadCount == 1)
        try await Task.sleep(for: .milliseconds(400))
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .delivered)
        hers.chat.isVisible = true
        try await Task.sleep(for: .milliseconds(400))
        await his.sync.sync()
        #expect(his.chat.status(of: his.chat.messages[0]) == .read)

        // Написать от чужого имени нельзя.
        let forged = ChatMessage(id: UUID(), senderID: his.wishlist.couple.me.id, text: "Это не я", createdAt: .now)
        await #expect(throws: (any Error).self) {
            try await hers.api.upsert(MessageRow(forged, couple: hers.wishlist.couple.id), into: "messages", ignoreDuplicates: true)
        }

        await his.chat.delete(his.chat.messages[0])
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.chat.messages.isEmpty)

        // Даты и удаление желания.
        try await hers.events.save(CoupleEvent(
            id: UUID(), kind: .firstDate, title: "Первое свидание", note: "Кофе", day: Day(year: 2025, month: 12, day: 20),
            repeatsYearly: true, createdAt: .now, updatedAt: .now
        ))
        try await hers.wishlist.delete(try #require(hers.wishlist.wishes.first { $0.title == "Кольцо" }))
        await hers.sync.sync()
        await his.sync.sync()
        #expect(his.events.events.map(\.title) == ["Первое свидание"])
        #expect(his.titles == ["Наушники"])

        // Он отключает её: доступ пропадает, данные с её телефона убираются, у него остаются.
        try await his.api.call("remove_partner")
        await his.sync.sync()
        await hers.sync.sync()
        #expect(hers.wasDetached)
        #expect(hers.wishlist.wishes.isEmpty)
        #expect(his.titles == ["Наушники"])

        // Новый код — и она снова в паре, с теми же данными.
        let second = try await his.api.call("create_invite", as: Invite.self)
        #expect(try await join(hers, code: second.code, name: "Аня") == "ok")
        #expect(hers.titles == ["Наушники"])
        #expect(hers.events.events.count == 1)

        // Удаление пары стирает всё у обоих.
        try await his.api.deleteAllImages(couple: his.wishlist.couple.id)
        try await his.api.call("delete_couple")
        await hers.sync.sync()
        #expect(hers.wasDetached)
        #expect(try await his.api.fetchSpace() == nil)
    }

    @Test func changesArriveOverTheLiveChannel() async throws {
        let his = try await device(polling: true)
        let hers = try await device(polling: true)
        defer { [his, hers].forEach { $0.stop() } }

        try await his.createCouple(myName: "Саша", partnerName: "Аня")
        let invite = try await his.api.call("create_invite", as: Invite.self)
        #expect(try await join(hers, code: invite.code, name: "Аня") == "ok")

        // Оба подключились к живому каналу. Дальше никто не вызывает синхронизацию вручную.
        #expect(await eventually { his.sync.isLive && hers.sync.isLive })
        #expect(await eventually { his.wishlist.couple.partner.isConnected })

        try await his.addWish("Билеты в театр")
        #expect(await eventually { hers.titles == ["Билеты в театр"] })

        await hers.chat.send(text: "Ого!")
        #expect(await eventually { his.chat.messages.map(\.text) == ["Ого!"] })
        #expect(await eventually { hers.chat.messages.first.map { hers.chat.status(of: $0) } == .delivered })

        his.chat.userIsTyping()
        #expect(await eventually { hers.typingSignals == 1 && hers.chat.isPartnerTyping })

        // Ответ, реакция и правка доходят сами.
        let first = try #require(his.chat.messages.first)
        await his.chat.send(text: "Что?", replyTo: first.id)
        await his.chat.react(to: first, with: "🔥")
        #expect(await eventually { hers.chat.messages.first?.reaction == "🔥" && hers.chat.messages.last?.replyToID == first.id })
        await hers.chat.edit(hers.chat.messages[0], text: "Ого, билеты!")
        #expect(await eventually { his.chat.messages.first?.text == "Ого, билеты!" && his.chat.messages.first?.editedAt != nil })
        // Чужое сообщение сервер править не даёт, а свою реакцию на своё не ставит.
        try await his.api.call("edit_message", ["p_id": first.id.serverText, "p_text": "Взлом"])
        try await hers.api.call("react_message", ["p_id": first.id.serverText, "p_reaction": "👍"])
        await his.sync.sync()
        #expect(his.chat.messages.first?.text == "Ого, билеты!")
        #expect(his.chat.messages.first?.reaction == "🔥")

        try await his.wishlist.setAvatar(Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]))
        #expect(await eventually { hers.wishlist.couple.partner.avatarID != nil })
        // Чужую аватарку не поменять.
        try await hers.api.update("members", id: his.wishlist.couple.me.id, fields: ["avatar_id": UUID().serverText])
        await hers.sync.sync()
        #expect(hers.wishlist.couple.partner.avatarID == his.wishlist.couple.me.avatarID)

        try await hers.wishlist.setStartedOn(Day(year: 2026, month: 1, day: 1))
        #expect(await eventually { his.wishlist.couple.startedOn == Day(year: 2026, month: 1, day: 1) })

        try await his.api.deleteAllImages(couple: his.wishlist.couple.id)
        try await his.api.call("delete_couple")
    }

    @Test func waitingRequestEndsOnlyWhenThePartnerHasNews() async throws {
        let his = try await device()
        let hers = try await device()
        defer { [his, hers].forEach { $0.stop() } }
        try await his.createCouple(myName: "Саша", partnerName: "Аня")
        let invite = try await his.api.call("create_invite", as: Invite.self)
        #expect(try await join(hers, code: invite.code, name: "Аня") == "ok")
        await his.sync.sync()

        func wait() async throws -> Task<Int, any Error> {
            let request = try await hers.api.waitRequest(since: hers.sync.newestRecord)
            return Task { (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode ?? 0 }
        }
        var finished = false
        let first = try await wait()
        Task { _ = try await first.value; finished = true }
        // Своё действие не будит.
        await hers.chat.send(text: "Я тут")
        await hers.sync.sync()
        try await Task.sleep(for: .milliseconds(500))
        #expect(finished == false)
        // Сообщение партнёра будит.
        await his.chat.send(text: "Привет")
        await his.sync.sync()
        #expect(await eventually(3) { finished })

        // Пока телефон не забрал сообщение, новый запрос отвечает сразу.
        #expect(try await wait().value == 200)
        await hers.sync.sync()
        await hers.sync.confirmDelivery()
        // Забрал: новостей нет, ждём желание.
        finished = false
        let third = try await wait()
        Task { _ = try await third.value; finished = true }
        try await Task.sleep(for: .milliseconds(500))
        #expect(finished == false)
        try await his.addWish("Плед")
        await his.sync.sync()
        #expect(await eventually(3) { finished })
        try await his.api.call("delete_couple")
    }

    @Test func passwordsAndKeysAreChecked() async throws {
        let device = try await device()
        defer { device.stop() }
        let email = try #require(await device.api.session?.email)

        let fresh = SupabaseClient(config: config, sessionStore: .fixed(nil))
        await #expect(throws: APIError.self) { try await fresh.signIn(email: email, password: "wrong password") }
        await #expect(throws: APIError.self) { _ = try await fresh.signUp(email: email, password: "another one") }

        // Без ключа приложения сервер не отвечает.
        let keyless = SupabaseClient(config: ServerConfig(url: config.url, anonKey: "nope"), sessionStore: .fixed(nil))
        await #expect(throws: APIError.self) { try await keyless.signIn(email: email, password: "correct horse") }

        // Пять неверных кодов — и подбор останавливается.
        struct Status: Decodable { let status: String }
        var last = ""
        for _ in 0..<6 {
            last = try await device.api.call("join_couple", ["p_code": "ZZZZZZZZ"], as: Status.self).status
        }
        #expect(last == "rate_limited")
    }
}
