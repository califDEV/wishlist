import SwiftUI

/// Особенные даты: что скоро и что уже было.
struct DatesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(WishlistStore.self) private var store
    @Environment(EventStore.self) private var events

    @State private var editor: Editor?
    @State private var isEditingStart = false
    @Namespace private var zoom

    private enum Editor: Identifiable {
        case new
        case edit(CoupleEvent)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let event): event.id.uuidString
            }
        }
    }

    var body: some View {
        let couple = store.couple
        let upcoming = events.upcoming(from: app.today)
        let past = events.past(from: app.today)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    if upcoming.isEmpty && past.isEmpty { empty }
                    if let first = upcoming.first {
                        Button { open(first.event) } label: { NextEvent(occurrence: first, couple: couple) }
                    }
                    if upcoming.count > 1 {
                        VStack(spacing: 26) {
                            ForEach(upcoming.dropFirst()) { occurrence in
                                Button { open(occurrence.event) } label: { UpcomingRow(occurrence: occurrence, couple: couple) }
                            }
                        }
                    }
                    if !past.isEmpty {
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Уже было")
                                .font(.display(.title3))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(past) { event in
                                Button { open(event) } label: { PastRow(event: event, couple: couple) }
                            }
                        }
                    }
                }
                .buttonStyle(SoftPressStyle())
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 110)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.smooth(duration: 0.35), value: events.events)
            }
            .scrollIndicators(.hidden)
            .background(Shared.background)
            .navigationTitle("Даты")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SyncBadge() }
            }
            .floatingAdd("Добавить дату", role: couple.me.role, zoomIn: zoom) { editor = .new }
        }
        .sheet(item: $editor) { editor in
            Group {
                switch editor {
                case .new: EventEditorScreen(original: nil)
                case .edit(let event): EventEditorScreen(original: event)
                }
            }
            .sharedState(app)
            .tint(couple.me.role.accent)
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $isEditingStart) {
            StartDateSheet()
                .sharedState(app)
                .tint(couple.me.role.accent)
        }
    }

    private func open(_ event: CoupleEvent) {
        // День начала отношений хранится в настройках пары: у него свой редактор.
        if event.kind == .relationshipStart {
            isEditingStart = true
        } else {
            editor = .edit(event)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Здесь будут ваши дни").font(.display(.title2))
            Text("Дни рождения, первое свидание, годовщины. Приложение напомнит заранее.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 24)
    }
}

/// Ближайшее событие: крупно, с отсчётом.
private struct NextEvent: View {
    let occurrence: Occurrence
    let couple: Couple

    var body: some View {
        let event = occurrence.event
        let role = event.personID.flatMap(couple.person(id:))?.role
        VStack(alignment: .leading, spacing: 20) {
            if let imageID = event.imageID {
                Shared.surface
                    .frame(height: 230)
                    .overlay { StoredImage(id: imageID, maxPixels: 1200).allowsHitTesting(false) }
                    .clipShape(.rect(cornerRadius: 28))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(occurrence.daysLeft == 0 ? "Сегодня" : Plural.days(occurrence.daysLeft))
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .foregroundStyle(role?.accent ?? .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text(event.title)
                    .font(.display(.title2))
                    .multilineTextAlignment(.leading)
                Text([occurrence.day.dayMonthText, occurrence.ageText].compactMap { $0 }.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                if !event.note.isEmpty {
                    Text(event.note)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct UpcomingRow: View {
    let occurrence: Occurrence
    let couple: Couple

    var body: some View {
        HStack(spacing: 14) {
            EventIcon(event: occurrence.event, couple: couple, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(occurrence.event.title).font(.display(.headline)).lineLimit(1)
                Text([occurrence.day.dayMonthText, occurrence.ageText].compactMap { $0 }.joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(occurrence.daysLeft == 0 ? "сегодня" : Plural.days(occurrence.daysLeft))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct PastRow: View {
    let event: CoupleEvent
    let couple: Couple

    var body: some View {
        HStack(spacing: 14) {
            EventIcon(event: event, couple: couple, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.display(.headline)).lineLimit(1)
                Text(event.day.longText).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .opacity(0.6)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
