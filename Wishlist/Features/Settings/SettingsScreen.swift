import SwiftUI

/// Профиль, партнёр, приватность, уведомления и управление парой.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(WishlistStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var myName = ""
    @State private var partnerName = ""
    @State private var confirmation: Confirmation?
    @State private var isInviting = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var isPickingAvatar = false

    @AppStorage(NotificationSetting.messages.rawValue) private var notifyMessages = true
    @AppStorage(NotificationSetting.wishes.rawValue) private var notifyWishes = true
    @AppStorage(NotificationSetting.events.rawValue) private var notifyEvents = true
    @AppStorage(NotificationSetting.dates.rawValue) private var notifyDates = true
    @AppStorage(NotificationSetting.daysBeforeKey) private var daysBefore = 3
    @State private var notificationsAllowed = true

    typealias Confirmation = ConfirmationKind

    enum ConfirmationKind: String, Identifiable {
        case removePartner, leave, delete, signOut
        var id: Self { self }

        func title(_ couple: Couple) -> String {
            switch self {
            case .removePartner: "Отключить \(couple.partner.name)?"
            case .leave: "Выйти из пары?"
            case .delete: "Удалить пару?"
            case .signOut: "Выйти из аккаунта?"
            }
        }

        var button: String {
            switch self {
            case .removePartner: "Отключить"
            case .leave, .signOut: "Выйти"
            case .delete: "Удалить всё"
            }
        }

        func message(_ couple: Couple) -> String {
            switch self {
            case .removePartner:
                "\(couple.partner.name) сразу потеряет доступ к желаниям, датам и чату. Данные останутся у вас, и партнёра можно будет пригласить снова."
            case .leave:
                "Общие желания, даты и переписка останутся у \(couple.partner.name), а с этого телефона исчезнут. Вернуться можно по новому коду."
            case .delete:
                "Желания, даты, переписка и фотографии удалятся у вас обоих. Отменить это нельзя."
            case .signOut:
                "Общие данные уберутся с телефона и вернутся, когда вы войдёте снова. То, что ещё не отправлено на сервер, потеряется."
            }
        }
    }

    var body: some View {
        let couple = store.couple
        NavigationStack {
            Form {
                profile(couple)
                partner(couple)
                if couple.isShared { privacy(couple) }
                notifications
                if couple.isShared { management(couple) }
                account
            }
            .disabled(isWorking)
            .scrollContentBackground(.hidden)
            .background(Shared.background)
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        saveNames()
                        dismiss()
                    }
                }
            }
            .errorAlert("Не получилось", message: $errorMessage)
            .alert(item: $confirmation, couple: couple, perform: perform)
            .sheet(isPresented: $isInviting) {
                InviteScreen()
                    .sharedState(app)
                    .tint(couple.me.role.accent)
                }
        }
        .task {
            myName = couple.me.name
            partnerName = couple.partner.name
            notificationsAllowed = await app.notifier.isAllowed()
        }
        .onChange(of: [notifyDates.description, "\(daysBefore)"]) {
            Task { await app.rescheduleDates() }
        }
    }

    private func setAvatar(_ data: Data?) {
        work { try await store.setAvatar(data) }
    }

    // MARK: Разделы

    private func profile(_ couple: Couple) -> some View {
        Section {
            HStack(spacing: 14) {
                Menu {
                    Button(couple.me.avatarID == nil ? "Выбрать фото" : "Выбрать другое фото", systemImage: "photo") {
                        isPickingAvatar = true
                    }
                    if couple.me.avatarID != nil {
                        Button("Убрать фото", systemImage: "trash", role: .destructive) { setAvatar(nil) }
                    }
                } label: {
                    PersonBadge(person: couple.me, size: 64)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(couple.me.role.onAccent)
                                .frame(width: 22, height: 22)
                                .background(couple.me.role.accent, in: .circle)
                                .overlay { Circle().strokeBorder(Shared.surface, lineWidth: 2) }
                        }
                }
                .accessibilityLabel("Моё фото")
                TextField("Моё имя", text: $myName)
                    .font(.headline)
                    .onSubmit(saveNames)
            }
            .photoPicker(isPresented: $isPickingAvatar) { setAvatar($0) }
        } header: {
            Text("Я")
        } footer: {
            if let email = app.session?.email, !email.isEmpty {
                Text("Аккаунт: \(email)")
            }
        }
        .listRowBackground(Shared.surface)
    }

    private func partner(_ couple: Couple) -> some View {
        Section("Партнёр") {
            HStack(spacing: 14) {
                PersonBadge(person: couple.partner)
                if couple.partner.isConnected {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(couple.partner.name).font(.headline)
                        Text(partnerStatus(couple.partner))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TextField("Имя партнёра", text: $partnerName)
                        .font(.headline)
                        .onSubmit(saveNames)
                }
            }
            if app.link == .waitingForPartner {
                Button("Пригласить по коду", systemImage: "person.badge.plus") { isInviting = true }
            }
        }
        .listRowBackground(Shared.surface)
    }

    private func partnerStatus(_ partner: Person) -> String {
        if partner.isOnline() { return "Подключён · в сети" }
        guard partner.sharesLastSeen, let seen = partner.lastSeenAt else { return "Подключён" }
        let style = Date.RelativeFormatStyle(presentation: .named, unitsStyle: .wide, locale: Locale(identifier: "ru_RU"))
        return "Подключён · в сети \(seen.formatted(style))"
    }

    private func privacy(_ couple: Couple) -> some View {
        Section {
            Toggle("Показывать, когда я в сети", isOn: Binding(
                get: { couple.me.sharesLastSeen },
                set: { value in work { try await store.setPrivacy(sharesLastSeen: value, sharesReadReceipts: couple.me.sharesReadReceipts) } }
            ))
            Toggle("Показывать, что я прочитал", isOn: Binding(
                get: { couple.me.sharesReadReceipts },
                set: { value in work { try await store.setPrivacy(sharesLastSeen: couple.me.sharesLastSeen, sharesReadReceipts: value) } }
            ))
        } header: {
            Text("Приватность")
        } footer: {
            Text("Всё, что есть в приложении, видите только вы двое. Эти настройки решают, что партнёр знает о вашей активности.")
        }
        .listRowBackground(Shared.surface)
    }

    private var notifications: some View {
        Section {
            if !notificationsAllowed {
                Button("Разрешить уведомления", systemImage: "bell.badge") {
                    Task {
                        if await app.notifier.requestPermission() {
                            notificationsAllowed = true
                            await app.rescheduleDates()
                        } else if let url = URL(string: UIApplication.openSettingsURLString) {
                            // Система спрашивает один раз. Дальше разрешение меняют в Настройках.
                            await UIApplication.shared.open(url)
                        }
                    }
                }
            }
            Toggle(NotificationSetting.messages.title, isOn: $notifyMessages)
            Toggle(NotificationSetting.wishes.title, isOn: $notifyWishes)
            Toggle(NotificationSetting.events.title, isOn: $notifyEvents)
            Toggle(NotificationSetting.dates.title, isOn: $notifyDates)
            if notifyDates {
                Picker("Напоминать заранее", selection: $daysBefore) {
                    Text("Только в сам день").tag(0)
                    Text("За день").tag(1)
                    Text("За 3 дня").tag(3)
                    Text("За неделю").tag(7)
                }
            }
        } header: {
            Text("Уведомления")
        } footer: {
            Text("О датах телефон напоминает сам, даже без интернета. О сообщениях и желаниях — пока телефон видит сервер. Не смахивайте приложение из списка открытых: тогда iOS не сможет его разбудить.")
        }
        .listRowBackground(Shared.surface)
    }

    private func management(_ couple: Couple) -> some View {
        Section {
            if couple.partner.isConnected {
                Button("Отключить партнёра") { confirmation = .removePartner }
                Button("Выйти из пары") { confirmation = .leave }
            }
            Button("Удалить пару и все данные", role: .destructive) { confirmation = .delete }
        } header: {
            Text("Пара")
        } footer: {
            Text("После отключения партнёра можно пригласить заново новым кодом: желания и даты сохранятся.")
        }
        .listRowBackground(Shared.surface)
    }

    @ViewBuilder
    private var account: some View {
        switch app.link {
        case .serverOff:
            Section {
                Text("Сервер не подключён: данные хранятся только на этом телефоне.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Shared.surface)
        case .signedOut:
            EmptyView()
        default:
            Section {
                if let sync = app.sync {
                    LabeledContent("Синхронизация", value: syncText(sync))
                }
                Button("Выйти из аккаунта") { confirmation = .signOut }
            }
            .listRowBackground(Shared.surface)
        }
    }

    private func syncText(_ sync: SyncEngine) -> String {
        switch sync.status {
        case .off: "выключена"
        case .syncing: "идёт…"
        case .upToDate: sync.isLive ? "в реальном времени" : "раз в 15 секунд"
        case .offline: sync.pending.isEmpty ? "нет сети" : "нет сети, ждут отправки: \(sync.pending.count)"
        case .failed(let message): "ошибка: \(message)"
        }
    }

    // MARK: Действия

    private func saveNames() {
        let couple = store.couple
        let me = myName.trimmed.isEmpty ? couple.me.name : myName
        let partner = partnerName.trimmed.isEmpty ? couple.partner.name : partnerName
        guard me.trimmed != couple.me.name || partner.trimmed != couple.partner.name else { return }
        work { try await store.rename(me: me, partner: partner) }
    }

    private func perform(_ confirmation: Confirmation) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                switch confirmation {
                case .removePartner: try await app.removePartner()
                case .leave: try await app.leaveCouple()
                case .delete: try await app.deleteCouple()
                case .signOut: await app.signOut()
                }
                if confirmation != .removePartner { dismiss() }
            } catch {
                errorMessage = error.userMessage
            }
        }
    }

    private func work(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch { errorMessage = error.userMessage }
        }
    }
}

private extension View {
    /// Подтверждение перед тем, что нельзя отменить.
    func alert(
        item: Binding<SettingsScreen.ConfirmationKind?>, couple: Couple, perform: @escaping (SettingsScreen.ConfirmationKind) -> Void
    ) -> some View {
        alert(
            item.wrappedValue?.title(couple) ?? "",
            isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
            presenting: item.wrappedValue
        ) { kind in
            Button(kind.button, role: .destructive) { perform(kind) }
            Button("Отмена", role: .cancel) {}
        } message: { kind in
            Text(kind.message(couple))
        }
    }
}
