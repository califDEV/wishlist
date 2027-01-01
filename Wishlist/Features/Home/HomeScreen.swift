import SwiftUI

/// Главная: мы двое, сколько мы вместе, и что нового.
struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(WishlistStore.self) private var store
    @Environment(EventStore.self) private var events
    @Environment(ChatStore.self) private var chat

    @State private var sheet: Sheet?
    @State private var isPickingPhoto = false
    @State private var errorMessage: String?
    @State private var actions = WishActions(store: AppModel.shared.wishlist)
    @Namespace private var zoom

    private enum Sheet: String, Identifiable {
        case settings, account, pairing, invite, startDate
        var id: Self { self }
    }

    var body: some View {
        let couple = store.couple
        NavigationStack {
            ScrollView {
                VStack(spacing: 36) {
                    hero(couple)
                    linkPrompt(couple)
                    news(couple)
                    wishes(couple)
                }
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Shared.background)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SyncBadge() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Настройки", systemImage: "gearshape") { sheet = .settings }
                        .tint(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { _ in TogetherScreen() }
            .navigationDestination(for: Wish.ID.self) { id in
                WishDetailScreen(wishID: id).zoomDestination(id: id, in: zoom)
            }
        }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsScreen()
                case .account: AccountScreen()
                case .pairing: PairingScreen()
                case .invite: InviteScreen()
                case .startDate: StartDateSheet()
                }
            }
            .sharedState(app)
            .tint(couple.me.role.accent)
        }
        .wishActionsHost(actions)
        .photoPicker(isPresented: $isPickingPhoto) { setPhoto($0) }
        .errorAlert("Не получилось", message: $errorMessage)
    }

    private func setPhoto(_ data: Data?) {
        Task {
            do { try await store.setPhoto(data) } catch { errorMessage = error.userMessage }
        }
    }

    // MARK: Мы

    private func hero(_ couple: Couple) -> some View {
        VStack(spacing: 30) {
            if couple.photoID == nil {
                Button { isPickingPhoto = true } label: { CoupleLights(couple: couple) }
                    .buttonStyle(SoftPressStyle())
                    .accessibilityHint("Добавить общее фото")
            } else {
                Menu {
                    Button("Выбрать другое фото", systemImage: "photo") { isPickingPhoto = true }
                    Button("Убрать фото", systemImage: "trash", role: .destructive) { setPhoto(nil) }
                } label: {
                    CoupleLights(couple: couple)
                }
                .buttonStyle(SoftPressStyle())
            }

            if let start = couple.startedOn, let stats = RelationshipStats(start: start, today: app.today) {
                NavigationLink(value: "together") {
                    VStack(spacing: 4) {
                        DaysCounter(days: stats.totalDays, size: 84)
                        Text(stats.isAnniversaryToday
                            ? "Сегодня \(Plural.years(stats.years)) вместе"
                            : "\(Plural.dayWord(stats.totalDays)) вместе")
                            .font(.display(.title3, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(SoftPressStyle())
            } else {
                VStack(spacing: 16) {
                    Text("\(couple.me.name) и \(couple.partner.name)")
                        .font(.display(.title, weight: .bold))
                    Button("Когда всё началось?") { sheet = .startDate }
                        .font(.display(.headline))
                        .foregroundStyle(couple.me.role.accent)
                        .frame(minHeight: 44)
                }
            }
        }
        .padding(.top, 28)
    }

    // MARK: Связь с партнёром

    @ViewBuilder
    private func linkPrompt(_ couple: Couple) -> some View {
        switch app.link {
        case .connected:
            EmptyView()
        case .serverOff:
            prompt("Пока только на этом телефоне", text: "Чтобы видеть всё вдвоём, подключите сервер: шаги есть в README проекта.")
        case .signedOut:
            prompt("Соедините два телефона", text: "Войдите, и желания, даты и чат станут общими.", button: "Войти или создать аккаунт") {
                sheet = .account
            }
        case .checking:
            HStack(spacing: 12) {
                ProgressView()
                Text(app.sync?.status == .offline ? "Нет связи с сервером" : "Проверяем аккаунт…")
                    .foregroundStyle(.secondary)
            }
        case .noCouple:
            prompt("Станьте парой", text: "Один создаёт пару и получает код, второй вводит его у себя.", button: "Создать пару или ввести код") {
                sheet = .pairing
            }
        case .waitingForPartner:
            prompt("\(couple.partner.name) ещё не здесь", text: "Отправьте код приглашения, и телефоны соединятся.", button: "Показать код") {
                sheet = .invite
            }
        }
    }

    private func prompt(_ title: String, text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.display(.title3))
            Text(text).foregroundStyle(.secondary)
            if let button {
                Button(button, action: action)
                    .buttonStyle(RoleButtonStyle(role: store.couple.me.role))
                    .padding(.top, 10)
            }
        }
        .card()
        .padding(.horizontal, 20)
    }

    // MARK: Что нового

    @ViewBuilder
    private func news(_ couple: Couple) -> some View {
        let next = events.upcoming(from: app.today).first { $0.daysLeft > 0 || $0.event.kind != .relationshipStart }
        if app.link == .connected || next != nil {
            VStack(spacing: 24) {
                if app.link == .connected { lastMessage(couple) }
                if let next { nextEvent(next, couple: couple) }
            }
            .padding(.horizontal, 20)
        }
    }

    private func lastMessage(_ couple: Couple) -> some View {
        let message = chat.messages.last
        let sender = message.flatMap { couple.person(id: $0.senderID) } ?? couple.partner
        return Button { app.tab = .chat } label: {
            HStack(spacing: 14) {
                PersonBadge(person: sender, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.map(chat.isMine) == true ? "Вы" : sender.name)
                        .font(.display(.headline))
                    Text(message.map { $0.imageID == nil ? $0.text : "Фотография" } ?? "Напишите первое сообщение")
                        .foregroundStyle(chat.unreadCount > 0 ? .primary : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if chat.unreadCount > 0 {
                    Text("\(chat.unreadCount)")
                        .font(.display(.footnote, weight: .bold))
                        .foregroundStyle(couple.partner.role.onAccent)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(couple.partner.role.accent, in: .capsule)
                        .accessibilityLabel("Непрочитанных: \(chat.unreadCount)")
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(SoftPressStyle())
        .accessibilityHint("Открыть чат")
    }

    private func nextEvent(_ next: Occurrence, couple: Couple) -> some View {
        Button { app.tab = .dates } label: {
            HStack(spacing: 14) {
                EventIcon(event: next.event, couple: couple, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(next.event.title)
                        .font(.display(.headline))
                        .lineLimit(1)
                    Text(next.whenText).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(SoftPressStyle())
        .accessibilityHint("Открыть даты")
    }

    // MARK: Желания обоих

    @ViewBuilder
    private func wishes(_ couple: Couple) -> some View {
        let list = store.wishes(for: nil, fulfilled: false)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Button { app.tab = .wishes } label: {
                    HStack {
                        Text("Желания").font(.display(.title3))
                        Spacer()
                        Text("Все \(list.count)").foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(SoftPressStyle())
                .padding(.horizontal, 20)

                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(list.prefix(10)) { wish in
                            NavigationLink(value: wish.id) {
                                WishCover(wish: wish, role: couple.role(of: wish.ownerID), titleStyle: .headline)
                                    .frame(width: 136)
                                    .zoomSource(id: wish.id, in: zoom)
                            }
                            .buttonStyle(SoftPressStyle())
                            .accessibilityLabel("\(wish.title), \(couple.person(id: wish.ownerID)?.name ?? "")")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Главное число: сколько дней вместе.
struct DaysCounter: View {
    let days: Int
    var size: CGFloat = 84

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0

    var body: some View {
        CountingText(value: shown)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .onChange(of: days, initial: true) { _, days in
                withAnimation(reduceMotion ? nil : .smooth(duration: 1.2)) { shown = Double(days) }
            }
            .accessibilityElement()
            .accessibilityLabel("\(days)")
    }
}

/// Значок события в цвете того, к кому оно относится.
struct EventIcon: View {
    let event: CoupleEvent
    let couple: Couple
    var size: CGFloat = 44

    var body: some View {
        let role = event.personID.flatMap(couple.person(id:))?.role
        Image(systemName: event.kind.symbol)
            .font(.system(size: size * 0.38, weight: .medium))
            .foregroundStyle(role?.accent ?? .white)
            .frame(width: size, height: size)
            .background(role?.wash ?? Shared.wash, in: .circle)
            .accessibilityHidden(true)
    }
}
