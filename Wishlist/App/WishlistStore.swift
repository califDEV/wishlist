import Foundation
import Observation

/// Пара и её желания: что показывают экраны и какие действия им доступны.
/// Каждое изменение сразу сохраняется на телефоне и встаёт в очередь на сервер.
@MainActor
@Observable
final class WishlistStore {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var couple = Couple.makeDefault()
    private(set) var wishes: [Wish] = []

    /// Партнёр добавил желание с другого телефона.
    @ObservationIgnored var onPartnerAddedWish: (Wish) -> Void = { _ in }
    /// Изменились данные пары: имена, дата начала, подключение партнёра.
    @ObservationIgnored var onCoupleChanged: () -> Void = {}

    @ObservationIgnored private let dependencies: AppDependencies

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    func load() async {
        do {
            if let saved: Couple = try await dependencies.cache.read(.couple) {
                couple = saved
            } else {
                // Сохраняем сразу: на эти id будут ссылаться желания.
                try await dependencies.cache.write(couple, to: .couple)
            }
            wishes = try await dependencies.cache.read(.wishes) ?? []
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func wish(id: Wish.ID) -> Wish? {
        wishes.first { $0.id == id }
    }

    /// Сначала «очень хочу», затем новые. Без `role` — желания обоих.
    func wishes(for role: Role?, fulfilled: Bool) -> [Wish] {
        let ownerID = role.map { couple.person($0).id }
        return wishes
            .filter { (ownerID == nil || $0.ownerID == ownerID) && $0.isFulfilled == fulfilled }
            .sorted {
                if $0.isTopWish != $1.isTopWish { return $0.isTopWish }
                return $0.createdAt > $1.createdAt
            }
    }

    // MARK: Желания

    func save(_ draft: WishDraft, replacing original: Wish? = nil) async throws {
        let wish = try draft.makeWish(replacing: original)
        let newPhotos = draft.photos.filter { $0.newData != nil }

        do {
            for photo in newPhotos {
                if let data = photo.newData {
                    try await dependencies.images.save(data, id: photo.id)
                }
            }
            try await persist(wish)
        } catch {
            await deleteLocalImages(newPhotos.map(\.id))
            throw error
        }
        for photo in newPhotos { await share(.uploadImage(photo.id)) }
        await share(.wish(wish))

        let removed = Set(original?.imageIDs ?? []).subtracting(wish.imageIDs)
        await deleteImages(Array(removed))
    }

    func setFulfilled(_ isFulfilled: Bool, for wish: Wish) async throws {
        var updated = wish
        updated.isFulfilled = isFulfilled
        updated.updatedAt = .now
        try await persist(updated)
        await share(.wish(updated))
    }

    func delete(_ wish: Wish) async throws {
        try requireLoaded()
        let remaining = wishes.filter { $0.id != wish.id }
        try await dependencies.cache.write(remaining, to: .wishes)
        wishes = remaining

        // На сервер уходит отметка об удалении: по ней желание исчезнет и у партнёра.
        var deleted = wish
        deleted.deletedAt = .now
        deleted.updatedAt = .now
        await share(.wish(deleted))
        await deleteImages(wish.imageIDs)
    }

    // MARK: Пара

    func rename(me: String, partner: String) async throws {
        var updated = couple
        updated.me.name = me.trimmed
        // Подключившийся партнёр сам выбирает, как его зовут.
        if !updated.partner.isConnected { updated.partner.name = partner.trimmed }
        try await update(updated)
        await share(.member(updated.me))
        if !updated.partner.isConnected { await share(.member(updated.partner)) }
    }

    func setStartedOn(_ day: Day?) async throws {
        var updated = couple
        updated.startedOn = day
        try await update(updated)
        await share(.couple(startedOn: updated.startedOn, photoID: updated.photoID))
    }

    /// Общая фотография пары. `nil` убирает её.
    func setPhoto(_ data: Data?) async throws {
        var updated = couple
        let old = couple.photoID
        if let data {
            let id = UUID()
            try await dependencies.images.save(data, id: id)
            updated.photoID = id
        } else {
            updated.photoID = nil
        }
        try await update(updated)
        if let id = updated.photoID { await share(.uploadImage(id)) }
        await share(.couple(startedOn: updated.startedOn, photoID: updated.photoID))
        if let old { await deleteImages([old]) }
    }

    /// Моё фото профиля. `nil` убирает его.
    func setAvatar(_ data: Data?) async throws {
        var updated = couple
        let old = couple.me.avatarID
        if let data {
            let id = UUID()
            try await dependencies.images.save(data, id: id)
            updated.me.avatarID = id
        } else {
            updated.me.avatarID = nil
        }
        try await update(updated)
        if let id = updated.me.avatarID { await share(.uploadImage(id)) }
        await share(.member(updated.me))
        if let old { await deleteImages([old]) }
    }

    func setPrivacy(sharesLastSeen: Bool, sharesReadReceipts: Bool) async throws {
        var updated = couple
        updated.me.sharesLastSeen = sharesLastSeen
        updated.me.sharesReadReceipts = sharesReadReceipts
        try await update(updated)
        await share(.member(updated.me))
    }

    // MARK: Связь с сервером

    /// Пара только что создана на сервере из той, что была на телефоне.
    /// Всё, что уже есть на телефоне, отправляется туда.
    func becomeShared(myName: String, partnerName: String, myRole: Role, startedOn: Day?, user: UUID) async throws {
        var updated = couple
        updated.me.name = myName
        updated.me.role = myRole
        updated.me.userID = user
        updated.partner.name = partnerName
        updated.partner.role = myRole.other
        updated.partner.userID = nil
        updated.startedOn = startedOn
        updated.isShared = true
        try await update(updated)
        await shareEverything()
    }

    /// Принимает пару с сервера.
    /// Если телефон до этого жил сам по себе, возвращает соответствие «человек на телефоне → человек на сервере»:
    /// по нему локальные данные переезжают в общую пару.
    func adopt(_ space: RemoteSpace, user: UUID) async -> [UUID: UUID]? {
        guard phase == .ready else { return nil }
        guard let me = space.members.first(where: { $0.userID == user }),
              let partner = space.members.first(where: { $0.id != me.id }) else { return nil }
        let isNew = !couple.isShared || couple.id != space.id
        let mapping = [couple.me.id: me.id, couple.partner.id: partner.id]
        let localStart = couple.startedOn

        var updated = Couple(id: space.id, me: me, partner: partner, startedOn: space.startedOn, photoID: space.photoID, isShared: true)
        if isNew, updated.startedOn == nil { updated.startedOn = localStart }
        // Аватарка, выбранная до соединения телефонов, переезжает в общую пару.
        if isNew, updated.me.avatarID == nil { updated.me.avatarID = couple.me.avatarID }
        guard updated != couple else { return nil }
        try? await update(updated)

        guard isNew else { return nil }
        wishes = wishes.map { wish in
            var wish = wish
            wish.ownerID = mapping[wish.ownerID] ?? me.id
            return wish
        }
        try? await dependencies.cache.write(wishes, to: .wishes)
        await shareEverything()
        if updated.startedOn != space.startedOn {
            await share(.couple(startedOn: updated.startedOn, photoID: updated.photoID))
        }
        return mapping
    }

    /// Изменения с сервера: правки и удаления партнёра.
    func apply(_ remote: [Wish], isFirstLoad: Bool) async {
        guard phase == .ready else { return }
        var added: [Wish] = []
        for wish in remote {
            let index = wishes.firstIndex { $0.id == wish.id }
            if wish.deletedAt != nil {
                guard let index else { continue }
                await deleteLocalImages(wishes[index].imageIDs)
                wishes.remove(at: index)
            } else if let index {
                await deleteLocalImages(Array(Set(wishes[index].imageIDs).subtracting(wish.imageIDs)))
                wishes[index] = wish
            } else {
                wishes.append(wish)
                added.append(wish)
            }
        }
        try? await dependencies.cache.write(wishes, to: .wishes)
        if !isFirstLoad { added.forEach(onPartnerAddedWish) }
    }

    /// Телефон больше не связан с парой: общие данные с него убираются.
    func resetToLocal() async {
        guard phase == .ready else { return }
        couple = .makeDefault()
        wishes = []
        try? await dependencies.cache.write(couple, to: .couple)
        try? await dependencies.cache.write(wishes, to: .wishes)
        onCoupleChanged()
    }

    // MARK: Внутреннее

    /// Пока данные не прочитаны, писать нельзя: повреждённый файл был бы затёрт пустым списком.
    private func requireLoaded() throws {
        guard phase == .ready else { throw CocoaError(.fileReadCorruptFile) }
    }

    private func update(_ updated: Couple) async throws {
        try requireLoaded()
        try await dependencies.cache.write(updated, to: .couple)
        couple = updated
        onCoupleChanged()
    }

    private func persist(_ wish: Wish) async throws {
        try requireLoaded()
        var updated = wishes
        if let index = updated.firstIndex(where: { $0.id == wish.id }) {
            updated[index] = wish
        } else {
            updated.append(wish)
        }
        try await dependencies.cache.write(updated, to: .wishes)
        wishes = updated
    }

    private func share(_ change: Change) async {
        guard couple.isShared else { return }
        await dependencies.sync?.enqueue(change, couple: couple.id)
    }

    private func shareEverything() async {
        if let photoID = couple.photoID { await share(.uploadImage(photoID)) }
        await share(.couple(startedOn: couple.startedOn, photoID: couple.photoID))
        if let avatarID = couple.me.avatarID {
            await share(.uploadImage(avatarID))
            await share(.member(couple.me))
        }
        for wish in wishes {
            for id in wish.imageIDs { await share(.uploadImage(id)) }
            await share(.wish(wish))
        }
    }

    /// Убирает картинки с телефона и с сервера.
    private func deleteImages(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        await deleteLocalImages(ids)
        await share(.deleteImages(ids))
    }

    /// Лишний файл картинки не повод показывать ошибку: желание уже сохранено.
    private func deleteLocalImages(_ ids: [UUID]) async {
        for id in ids {
            try? await dependencies.images.delete(id: id)
        }
    }
}
