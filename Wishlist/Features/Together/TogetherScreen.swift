import SwiftUI

/// Сколько мы вместе: дни, месяцы, годы и ближайшая годовщина.
struct TogetherScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(WishlistStore.self) private var store
    @State private var isEditingDate = false

    var body: some View {
        let couple = store.couple
        ScrollView {
            if let start = couple.startedOn, let stats = RelationshipStats(start: start, today: app.today) {
                VStack(spacing: 44) {
                    VStack(spacing: 6) {
                        Text("Мы вместе уже")
                            .font(.display(.title3, weight: .medium))
                            .foregroundStyle(.secondary)
                        DaysCounter(days: stats.totalDays, size: 104)
                        Text(Plural.dayWord(stats.totalDays))
                            .font(.display(.title2))
                        Text(stats.breakdownText)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    }
                    HStack(alignment: .top) {
                        figure(stats.totalMonths, Plural.form(stats.totalMonths, "полный месяц", "полных месяца", "полных месяцев"), role: couple.me.role)
                        figure(stats.years, Plural.form(stats.years, "полный год", "полных года", "полных лет"), role: couple.partner.role)
                    }
                    anniversary(stats, couple: couple)
                    startRow(stats)
                }
                .padding(.horizontal, 20)
                .padding(.top, 36)
                .padding(.bottom, 40)
            } else {
                ContentUnavailableView {
                    Label("Дата не указана", systemImage: "heart")
                } description: {
                    Text("Укажите день начала отношений, и здесь появится счётчик.")
                } actions: {
                    Button("Указать дату") { isEditingDate = true }
                }
                .padding(.top, 80)
            }
        }
        .background(Shared.background)
        .navigationTitle("Вместе")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isEditingDate) {
            StartDateSheet()
                .sharedState(app)
                .tint(couple.me.role.accent)
        }
    }

    private func figure(_ value: Int, _ label: String, role: Role) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .foregroundStyle(role.accent)
            Text(label).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// Путь до годовщины: линия идёт от одного цвета к другому.
    private func anniversary(_ stats: RelationshipStats, couple: Couple) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("До \(stats.nextAnniversaryNumber)-й годовщины")
                    .font(.display(.title3))
                Spacer()
                Text(Plural.days(stats.daysUntilAnniversary))
                    .font(.display(.title3))
            }
            GeometryReader { proxy in
                Capsule().fill(Shared.wash)
                    .overlay(alignment: .leading) {
                        LinearGradient(
                            colors: [couple.me.role.accent, couple.partner.role.accent], startPoint: .leading, endPoint: .trailing
                        )
                        .mask(alignment: .leading) {
                            Capsule().frame(width: max(8, proxy.size.width * stats.yearProgress))
                        }
                    }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(stats.nextAnniversary.longText).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func startRow(_ stats: RelationshipStats) -> some View {
        Button {
            isEditingDate = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Начало отношений")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(stats.start.numericText)
                        .font(.display(.title3))
                        .monospacedDigit()
                }
                Spacer()
                Text("Изменить")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            .contentShape(.rect)
        }
        .buttonStyle(SoftPressStyle())
    }
}

/// Выбор дня, с которого идёт отсчёт.
struct StartDateSheet: View {
    @Environment(WishlistStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date.now
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("День", selection: $date, in: ...Date.now, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                } footer: {
                    Text("Дата общая: партнёр увидит её у себя, а счётчик у обоих будет одинаковым.")
                }
                .listRowBackground(Shared.surface)

                if store.couple.startedOn != nil {
                    Section {
                        Button("Убрать дату", role: .destructive) { save(nil) }
                    }
                    .listRowBackground(Shared.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Shared.background)
            .navigationTitle("Когда всё началось")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save(Day(date)) }
                }
            }
            .errorAlert("Дата не сохранилась", message: $errorMessage)
        }
        .onAppear {
            if let day = store.couple.startedOn { date = day.date() }
        }
    }

    private func save(_ day: Day?) {
        Task {
            do {
                try await store.setStartedOn(day)
                dismiss()
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}
