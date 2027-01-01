import Foundation

/// Место в паре. У каждого места своя палитра: бирюзовая и розовая.
/// Цвет закреплён за человеком, поэтому на обоих телефонах он одинаковый.
enum Role: String, CaseIterable, Identifiable, Codable, Sendable {
    case teal, pink

    var id: Self { self }
    var other: Role { self == .teal ? .pink : .teal }
}

struct Person: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    var name: String
    var role: Role
    /// Аккаунт, который занял это место. `nil`, пока человек не подключился.
    var userID: UUID?
    /// Фото профиля.
    var avatarID: UUID?
    var lastSeenAt: Date?
    /// Приватность: показывать ли партнёру, когда я был в сети и что я прочитал.
    var sharesLastSeen: Bool
    var sharesReadReceipts: Bool

    init(
        id: UUID = UUID(),
        name: String,
        role: Role,
        userID: UUID? = nil,
        avatarID: UUID? = nil,
        lastSeenAt: Date? = nil,
        sharesLastSeen: Bool = true,
        sharesReadReceipts: Bool = true
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.userID = userID
        self.avatarID = avatarID
        self.lastSeenAt = lastSeenAt
        self.sharesLastSeen = sharesLastSeen
        self.sharesReadReceipts = sharesReadReceipts
    }

    var isConnected: Bool { userID != nil }

    /// В сети, если телефон отмечался меньше полутора минут назад.
    func isOnline(now: Date = .now) -> Bool {
        guard sharesLastSeen, let lastSeenAt else { return false }
        return now.timeIntervalSince(lastSeenAt) < 90
    }

    // Файлы первой версии хранили только `id` и `name`.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        role = try container.decodeIfPresent(Role.self, forKey: .role) ?? .teal
        userID = try container.decodeIfPresent(UUID.self, forKey: .userID)
        avatarID = try container.decodeIfPresent(UUID.self, forKey: .avatarID)
        lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        sharesLastSeen = try container.decodeIfPresent(Bool.self, forKey: .sharesLastSeen) ?? true
        sharesReadReceipts = try container.decodeIfPresent(Bool.self, forKey: .sharesReadReceipts) ?? true
    }
}

/// Двое и их общее пространство. `me` и `partner` — с точки зрения этого телефона.
struct Couple: Hashable, Codable, Sendable {
    var id: UUID
    var me: Person
    var partner: Person
    /// День начала отношений.
    var startedOn: Day?
    /// Общая фотография на главной.
    var photoID: UUID?
    /// Пара создана на сервере и синхронизируется. Иначе данные живут только на телефоне.
    var isShared: Bool

    init(id: UUID = UUID(), me: Person, partner: Person, startedOn: Day? = nil, photoID: UUID? = nil, isShared: Bool = false) {
        self.id = id
        self.me = me
        self.partner = partner
        self.startedOn = startedOn
        self.photoID = photoID
        self.isShared = isShared
    }

    static func makeDefault() -> Couple {
        Couple(me: Person(name: "Я", role: .teal), partner: Person(name: "Девушка", role: .pink))
    }

    /// Сначала я, потом партнёр: в таком порядке идут списки и переключатель.
    var roles: [Role] { [me.role, partner.role] }

    func role(of personID: UUID) -> Role {
        personID == partner.id ? partner.role : me.role
    }

    func person(_ role: Role) -> Person {
        me.role == role ? me : partner
    }

    func person(id: UUID) -> Person? {
        [me, partner].first { $0.id == id }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        me = try container.decode(Person.self, forKey: .me)
        partner = try container.decode(Person.self, forKey: .partner)
        startedOn = try container.decodeIfPresent(Day.self, forKey: .startedOn)
        photoID = try container.decodeIfPresent(UUID.self, forKey: .photoID)
        isShared = try container.decodeIfPresent(Bool.self, forKey: .isShared) ?? false
        if partner.role == me.role { partner.role = me.role.other }
    }
}
