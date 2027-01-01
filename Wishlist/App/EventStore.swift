import Foundation
import Observation

/// Памятные даты пары.
@MainActor
@Observable
final class EventStore {
    private(set) var events: [CoupleEvent] = []

    /// Список изменился: пора пересобрать напоминания.
    @ObservationIgnored var onChange: () -> Void = {}
    /// Партнёр добавил или изменил событие.
    @ObservationIgnored var onPartnerChangedEvent: (CoupleEvent) -> Void = { _ in }

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let couple: () -> Couple

    init(dependencies: AppDependencies, couple: @escaping () -> Couple) {
        self.dependencies = dependencies
        self.couple = couple
    }

    func load() async {
        events = (try? await dependencies.cache.read(.events)) ?? []
    }

    /// Ближайшие события вместе с днём начала отношений.
    func upcoming(from today: Day = .today()) -> [Occurrence] {
        (events + [relationshipStart].compactMap { $0 }).upcoming(from: today)
    }

    /// Разовые события, которые уже прошли.
    func past(from today: Day = .today()) -> [CoupleEvent] {
        events.filter { $0.nextOccurrence(from: today) == nil }.sorted { $0.day > $1.day }
    }

    /// День начала отношений как событие. Хранится в настройках пары, а не в списке.
    var relationshipStart: CoupleEvent? {
        let couple = couple()
        guard let day = couple.startedOn else { return nil }
        return CoupleEvent(
            id: couple.id, kind: .relationshipStart, title: "Наша годовщина", note: "", day: day,
            repeatsYearly: true, createdAt: .distantPast, updatedAt: .distantPast
        )
    }

    /// `newPhoto` — только что выбранная фотография. `nil` оставляет ту, что указана в событии.
    func save(_ event: CoupleEvent, newPhoto: Data? = nil) async throws {
        var event = event
        let old = events.first { $0.id == event.id }?.imageID
        if let newPhoto {
            let id = UUID()
            try await dependencies.images.save(newPhoto, id: id)
            event.imageID = id
        }
        event.updatedAt = .now

        var updated = events
        if let index = updated.firstIndex(where: { $0.id == event.id }) {
            updated[index] = event
        } else {
            updated.append(event)
        }
        try await dependencies.cache.write(updated, to: .events)
        events = updated

        if newPhoto != nil, let id = event.imageID { await share(.uploadImage(id)) }
        await share(.event(event))
        if let old, old != event.imageID { await deleteImage(old) }
        onChange()
    }

    func delete(_ event: CoupleEvent) async throws {
        let remaining = events.filter { $0.id != event.id }
        try await dependencies.cache.write(remaining, to: .events)
        events = remaining

        var deleted = event
        deleted.deletedAt = .now
        deleted.updatedAt = .now
        await share(.event(deleted))
        if let id = event.imageID { await deleteImage(id) }
        onChange()
    }

    func apply(_ remote: [CoupleEvent], isFirstLoad: Bool) async {
        var changed: [CoupleEvent] = []
        for event in remote {
            let index = events.firstIndex { $0.id == event.id }
            if event.deletedAt != nil {
                guard let index else { continue }
                if let id = events[index].imageID { try? await dependencies.images.delete(id: id) }
                events.remove(at: index)
            } else if let index {
                if Self.differs(events[index], event) { changed.append(event) }
                events[index] = event
            } else {
                events.append(event)
                changed.append(event)
            }
        }
        try? await dependencies.cache.write(events, to: .events)
        onChange()
        if !isFirstLoad { changed.forEach(onPartnerChangedEvent) }
    }

    /// Телефон присоединился к паре: локальные события переезжают в неё.
    func migrate(people: [UUID: UUID]) async {
        events = events.map { event in
            var event = event
            event.personID = event.personID.flatMap { people[$0] }
            return event
        }
        try? await dependencies.cache.write(events, to: .events)
        await shareEverything()
    }

    func shareEverything() async {
        for event in events {
            if let id = event.imageID { await share(.uploadImage(id)) }
            await share(.event(event))
        }
    }

    func reset() async {
        events = []
        try? await dependencies.cache.write(events, to: .events)
        onChange()
    }

    /// Отличается ли то, что видит человек. Время правки не считается.
    private static func differs(_ old: CoupleEvent, _ new: CoupleEvent) -> Bool {
        var old = old
        old.updatedAt = new.updatedAt
        return old != new
    }

    private func share(_ change: Change) async {
        let couple = couple()
        guard couple.isShared else { return }
        await dependencies.sync?.enqueue(change, couple: couple.id)
    }

    private func deleteImage(_ id: UUID) async {
        try? await dependencies.images.delete(id: id)
        await share(.deleteImages([id]))
    }
}
