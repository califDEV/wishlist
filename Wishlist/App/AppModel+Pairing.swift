import Foundation

// Аккаунт и пара: вход, приглашение, отвязка.
extension AppModel {
    private var server: SupabaseClient {
        get throws {
            guard let api else { throw PairingError.serverOff }
            return api
        }
    }

    // MARK: Аккаунт

    func signIn(email: String, password: String) async throws {
        try await server.signIn(email: email.trimmed, password: password)
        await didSignIn()
    }

    /// Возвращает `true`, если сервер ждёт подтверждения почты: войти можно после перехода по ссылке из письма.
    func signUp(email: String, password: String) async throws -> Bool {
        switch try await server.signUp(email: email.trimmed, password: password) {
        case .confirmationRequired:
            return true
        case .signedIn:
            await didSignIn()
            return false
        }
    }

    private func didSignIn() async {
        session = await api?.session
        markSpaceUnknown()
        sync?.start()
        await sync?.sync()
        await notifier.requestPermission()
    }

    /// Выход. Общие данные убираются с телефона и вернутся после входа.
    func signOut() async {
        sync?.stop()
        session = nil
        await api?.signOut()
        if wishlist.couple.isShared { await forgetSharedData() }
    }

    // MARK: Пара

    /// Создаёт пару из того, что уже есть на телефоне: имена, желания и даты переезжают на сервер.
    func createCouple(myName: String, partnerName: String, myRole: Role, startedOn: Day?) async throws {
        struct Parameters: Encodable, Sendable {
            let pCouple: UUID
            let pMe: UUID
            let pPartner: UUID
            let pMyName: String
            let pPartnerName: String
            let pMyRole: Role
            let pStartedOn: Day?
        }
        guard let user = session?.userID else { throw PairingError.serverOff }
        let couple = wishlist.couple
        try await server.call("create_couple", Parameters(
            pCouple: couple.id, pMe: couple.me.id, pPartner: couple.partner.id,
            pMyName: myName.trimmed, pPartnerName: partnerName.trimmed, pMyRole: myRole, pStartedOn: startedOn
        ))
        try await wishlist.becomeShared(
            myName: myName.trimmed, partnerName: partnerName.trimmed, myRole: myRole, startedOn: startedOn, user: user
        )
        await events.shareEverything()
        markSpaceKnown()
        sync?.syncSoon()
    }

    /// Новый код приглашения. Прежний перестаёт действовать.
    func makeInvite() async throws -> Invite {
        try await server.call("create_invite", as: Invite.self)
    }

    func previewInvite(_ code: String) async throws -> InvitePreview {
        struct Reply: Decodable, Sendable {
            let status: String
            let inviterName: String?
            let yourName: String?
            let role: Role?
        }
        let reply = try await server.call("preview_invite", ["p_code": code], as: Reply.self)
        try Self.check(reply.status)
        return InvitePreview(inviterName: reply.inviterName ?? "", yourName: reply.yourName ?? "", role: reply.role ?? .pink)
    }

    /// Подключает этот аккаунт к паре. Желания и даты с телефона добавляются к общим.
    func join(code: String, name: String) async throws {
        struct Reply: Decodable, Sendable { let status: String }
        let reply = try await server.call("join_couple", ["p_code": code, "p_name": name.trimmed], as: Reply.self)
        try Self.check(reply.status)
        await sync?.sync()
        sync?.nudgePartner(from: wishlist.couple.me.id)
    }

    /// Отключает партнёра: он теряет доступ, общие данные остаются у меня. Потом можно пригласить заново.
    func removePartner() async throws {
        try await server.call("remove_partner")
        sync?.nudgePartner(from: wishlist.couple.me.id)
        await sync?.sync()
    }

    /// Выхожу из пары сам: данные остаются у партнёра, с моего телефона убираются.
    func leaveCouple() async throws {
        let me = wishlist.couple.me.id
        try await server.call("leave_couple")
        sync?.nudgePartner(from: me)
        await forgetSharedData()
        markSpaceKnown()
    }

    /// Удаляет пару целиком: желания, даты, переписку и фотографии у обоих.
    func deleteCouple() async throws {
        let couple = wishlist.couple
        try await server.deleteAllImages(couple: couple.id)
        try await server.call("delete_couple")
        sync?.nudgePartner(from: couple.me.id)
        await forgetSharedData()
        markSpaceKnown()
    }

    private static func check(_ status: String) throws {
        switch status {
        case "ok": return
        case "rate_limited": throw PairingError.rateLimited
        case "already_in_couple": throw PairingError.alreadyInCouple
        default: throw PairingError.invalidCode
        }
    }
}
