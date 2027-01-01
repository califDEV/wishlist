import Foundation
import Testing
@testable import Wishlist

struct WishDraftTests {
    private let owner = UUID()

    @Test(arguments: [
        ("12 990", "12990"), ("12\u{00A0}990", "12990"), ("499,50", "499.5"), ("499.50", "499.5"), ("0", "0"),
    ])
    func parsesPrice(text: String, expected: String) {
        #expect(PriceParser.parse(text) == Decimal(string: expected))
    }

    @Test(arguments: ["", "abc", "-5", "1.2.3", "1,299", "12 руб"])
    func rejectsBadPrice(text: String) {
        #expect(PriceParser.parse(text) == nil)
    }

    @Test(arguments: [
        ("https://www.ozon.ru/product/1?a=b", "https://www.ozon.ru/product/1?a=b"),
        ("ozon.ru/t/abc", "https://ozon.ru/t/abc"),
        ("Кроссовки, смотри: https://example.com/x", "https://example.com/x"),
    ])
    func parsesLink(text: String, expected: String) {
        #expect(LinkParser.parse(text)?.absoluteString == expected)
    }

    @Test(arguments: ["просто текст", "me@example.com", "javascript:alert(1)"])
    func rejectsBadLink(text: String) {
        #expect(LinkParser.parse(text) == nil)
    }

    @Test func requiresTitle() {
        var draft = WishDraft(ownerID: owner, currency: .rub)
        draft.title = "  "
        #expect(throws: WishDraft.ValidationError.emptyTitle) { try draft.makeWish() }
    }

    @Test func editingKeepsIdentityAndUnchangedFields() throws {
        var draft = WishDraft(ownerID: owner, currency: .eur)
        draft.title = "Камера"
        draft.priceText = "499,50"
        draft.links = [.init(text: "example.com/a"), .init(text: "")]
        var original = try draft.makeWish()
        original.isFulfilled = true

        let edited = try WishDraft(editing: original, defaultCurrency: .rub).makeWish(replacing: original)
        var expected = original
        expected.updatedAt = edited.updatedAt
        #expect(edited == expected)
    }

    @Test func reportsEachInvalidFieldInScreenOrder() {
        var draft = WishDraft(ownerID: owner, currency: .rub)
        draft.priceText = "дорого"
        draft.links = [.init(text: "example.com"), .init(text: "не ссылка")]
        #expect(draft.errors.map(\.field) == [.title, .price, .link(draft.links[1].id)])
        #expect(draft.errors.map(\.error) == [.emptyTitle, .invalidPrice, .invalidLink])
    }

    @Test(arguments: [(1, "1 желание"), (3, "3 желания"), (5, "5 желаний"), (11, "11 желаний"), (21, "21 желание"), (112, "112 желаний")])
    func declinesCount(count: Int, expected: String) throws {
        var draft = WishDraft(ownerID: owner, currency: .rub)
        draft.title = "Книга"
        #expect(Array(repeating: try draft.makeWish(), count: count).countText == expected)
    }

    @Test func totalsKeepCurrenciesApart() throws {
        let wishes = try [("100", Currency.rub), ("50,5", .usd), ("200", .rub), ("", .eur)].map {
            var draft = WishDraft(ownerID: owner, currency: $0.1)
            draft.title = "Книга"
            draft.priceText = $0.0
            return try draft.makeWish()
        }
        #expect(wishes.totals == [Money(amount: 300, currency: .rub), Money(amount: Decimal(string: "50.5")!, currency: .usd)])
    }
}
