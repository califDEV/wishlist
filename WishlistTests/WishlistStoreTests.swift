import Foundation
import Testing
@testable import Wishlist

@MainActor
struct WishlistStoreTests {
    private let directory = URL.temporaryDirectory.appending(path: "wishlist-tests-\(UUID().uuidString)")

    private func makeStore() async -> WishlistStore {
        let store = WishlistStore(dependencies: .local(directory: directory))
        await store.load()
        return store
    }

    private func draft(_ title: String, _ role: Role, in store: WishlistStore) -> WishDraft {
        var draft = WishDraft(ownerID: store.couple.person(role).id, currency: .rub)
        draft.title = title
        return draft
    }

    @Test func wishesSurviveRestartAndStayWithTheirOwner() async throws {
        let store = await makeStore()
        try await store.rename(me: "Саша", partner: "Аня")
        try await store.save(draft("Наушники", .teal, in: store))
        try await store.save(draft("Кольцо", .pink, in: store))

        let reopened = await makeStore()
        #expect(reopened.phase == .ready)
        #expect(reopened.couple.partner.name == "Аня")
        #expect(reopened.wishes(for: .teal, fulfilled: false).map(\.title) == ["Наушники"])
        #expect(reopened.wishes(for: .pink, fulfilled: false).map(\.title) == ["Кольцо"])
    }

    @Test func photosAreSavedReplacedAndDeleted() async throws {
        let store = await makeStore()
        let images = AppDependencies.local(directory: directory).images
        let first = UUID(), second = UUID()

        var draft = draft("Платье", .pink, in: store)
        draft.photos = [.init(id: first, newData: Data([1]))]
        try await store.save(draft)
        #expect(try await images.data(for: first) == Data([1]))

        let wish = try #require(store.wishes.first)
        var edit = WishDraft(editing: wish, defaultCurrency: .rub)
        edit.photos = [.init(id: second, newData: Data([2]))]
        try await store.save(edit, replacing: wish)
        await #expect(throws: (any Error).self) { try await images.data(for: first) }
        #expect(try await images.data(for: second) == Data([2]))

        try await store.delete(try #require(store.wishes.first))
        #expect(store.wishes.isEmpty)
        await #expect(throws: (any Error).self) { try await images.data(for: second) }
    }

    @Test func fulfilledWishesMoveAndTopWishesGoFirst() async throws {
        let store = await makeStore()
        var top = draft("Главное", .teal, in: store)
        top.isTopWish = true
        try await store.save(top)
        try await store.save(draft("Обычное", .teal, in: store))
        #expect(store.wishes(for: .teal, fulfilled: false).map(\.title) == ["Главное", "Обычное"])

        try await store.setFulfilled(true, for: try #require(store.wishes.first))
        #expect(store.wishes(for: .teal, fulfilled: false).map(\.title) == ["Обычное"])
        #expect(store.wishes(for: .teal, fulfilled: true).map(\.title) == ["Главное"])
    }

    @Test func damagedFileIsReportedAndNotOverwritten() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "wishes.json")
        try Data("broken".utf8).write(to: file)

        let store = await makeStore()
        guard case .failed = store.phase else { Issue.record("Ожидалась ошибка загрузки"); return }
        await #expect(throws: (any Error).self) { try await store.save(draft("Новое", .teal, in: store)) }
        #expect(try Data(contentsOf: file) == Data("broken".utf8))
    }

    @Test func changesInOneListDoNotTouchTheOther() async throws {
        let store = await makeStore()
        try await store.save(draft("Моё", .teal, in: store))
        try await store.save(draft("Её", .pink, in: store))
        let hers = store.wishes(for: .pink, fulfilled: false)

        let mine = try #require(store.wishes(for: .teal, fulfilled: false).first)
        var edit = WishDraft(editing: mine, defaultCurrency: .rub)
        edit.title = "Моё новое"
        try await store.save(edit, replacing: mine)
        #expect(store.wishes(for: .teal, fulfilled: false).map(\.title) == ["Моё новое"])
        #expect(store.wishes(for: .pink, fulfilled: false) == hers)

        try await store.delete(try #require(store.wishes(for: .teal, fulfilled: false).first))
        #expect(store.wishes(for: .teal, fulfilled: false).isEmpty)
        #expect(store.wishes(for: .pink, fulfilled: false) == hers)
    }

    @Test func changingOwnerMovesWishBetweenLists() async throws {
        let store = await makeStore()
        try await store.save(draft("Плед", .teal, in: store))
        let wish = try #require(store.wishes.first)
        var edit = WishDraft(editing: wish, defaultCurrency: .rub)
        edit.ownerID = store.couple.partner.id
        try await store.save(edit, replacing: wish)
        #expect(store.wishes(for: .teal, fulfilled: false).isEmpty)
        #expect(store.wishes(for: .pink, fulfilled: false).map(\.id) == [wish.id])
    }
}
