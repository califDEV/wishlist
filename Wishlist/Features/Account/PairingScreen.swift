import SwiftUI

/// Создание пары или подключение к ней по коду.
struct PairingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    NavigationLink {
                        CreateCoupleForm(onDone: { dismiss() })
                    } label: {
                        option(
                            symbol: "heart.circle.fill", title: "Создать пару",
                            text: "Вы получите код и покажете его партнёру. Желания и даты с этого телефона станут общими."
                        )
                    }
                    NavigationLink {
                        JoinCoupleForm(onDone: { dismiss() })
                    } label: {
                        option(
                            symbol: "number.circle.fill", title: "У меня есть код",
                            text: "Партнёр уже создал пару и прислал вам код приглашения."
                        )
                    }
                }
                .buttonStyle(.plain)
                .padding(20)
            }
            .background(Shared.background)
            .navigationTitle("Пара")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }

    private func option(symbol: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.display(.headline))
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .card()
        .contentShape(.rect)
    }
}

private struct CreateCoupleForm: View {
    let onDone: () -> Void

    @Environment(AppModel.self) private var app
    @State private var myName = ""
    @State private var partnerName = ""
    @State private var myRole = Role.teal
    @State private var knowsStart = false
    @State private var start = Date.now
    @State private var invite: Invite?
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var canCreate: Bool {
        !myName.trimmed.isEmpty && !partnerName.trimmed.isEmpty && !isWorking
    }

    var body: some View {
        if let invite {
            InviteView(invite: invite, partnerName: partnerName, onRefresh: nil, onDone: onDone)
                .navigationBarBackButtonHidden()
        } else {
            form
        }
    }

    private var form: some View {
        Form {
            Section("Как вас зовут") {
                LabeledContent("Я") {
                    TextField("Имя", text: $myName).multilineTextAlignment(.trailing)
                }
                LabeledContent("Партнёр") {
                    TextField("Имя", text: $partnerName).multilineTextAlignment(.trailing)
                }
            }
            .listRowBackground(Shared.surface)

            Section {
                HStack(spacing: 10) {
                    ForEach(Role.allCases) { role in
                        Button {
                            withAnimation(.snappy) { myRole = role }
                        } label: {
                            Text(role == .teal ? "Бирюзовый" : "Розовый")
                                .font(.headline)
                                .foregroundStyle(myRole == role ? role.onAccent : role.accent)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(myRole == role ? role.accent : role.wash, in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(myRole == role ? .isSelected : [])
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Text("Мой цвет")
            } footer: {
                Text("Партнёру достанется второй. Цвета одинаковые на обоих телефонах.")
            }

            Section {
                Toggle("Указать день начала отношений", isOn: $knowsStart.animation())
                if knowsStart {
                    DatePicker("День", selection: $start, in: ...Date.now, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }
            }
            .listRowBackground(Shared.surface)

            Section {
                Button(action: create) {
                    if isWorking { ProgressView() } else { Text("Создать пару") }
                }
                .buttonStyle(RoleButtonStyle(role: myRole))
                .disabled(!canCreate)
                .opacity(canCreate || isWorking ? 1 : 0.5)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Shared.background)
        .navigationTitle("Новая пара")
        .errorAlert("Пара не создалась", message: $errorMessage)
        .onAppear {
            let couple = app.wishlist.couple
            if myName.isEmpty, couple.me.name != "Я" { myName = couple.me.name }
            if partnerName.isEmpty, couple.partner.name != "Девушка" { partnerName = couple.partner.name }
            myRole = couple.me.role
            if let day = couple.startedOn {
                knowsStart = true
                start = day.date()
            }
        }
    }

    private func create() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await app.createCouple(
                    myName: myName, partnerName: partnerName, myRole: myRole, startedOn: knowsStart ? Day(start) : nil
                )
                invite = try await app.makeInvite()
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}

private struct JoinCoupleForm: View {
    let onDone: () -> Void

    @Environment(AppModel.self) private var app
    @State private var code = ""
    @State private var name = ""
    @State private var preview: InvitePreview?
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var cleanCode: String {
        String(code.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
    }

    var body: some View {
        Form {
            if let preview {
                confirmation(preview)
            } else {
                Section {
                    TextField("ABCD-EFGH", text: $code)
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onSubmit(check)
                } header: {
                    Text("Код приглашения")
                } footer: {
                    Text("Восемь букв и цифр. Код действует сутки и срабатывает один раз.")
                }
                .listRowBackground(Shared.surface)

                Section {
                    Button(action: check) {
                        if isWorking { ProgressView() } else { Text("Проверить код") }
                    }
                    .buttonStyle(RoleButtonStyle(role: app.wishlist.couple.me.role))
                    .disabled(cleanCode.count < 8 || isWorking)
                    .opacity(cleanCode.count == 8 || isWorking ? 1 : 0.5)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Shared.background)
        .navigationTitle("Подключиться")
        .errorAlert("Не получилось", message: $errorMessage)
        .animation(.smooth, value: preview)
    }

    /// Перед подключением показываем, к кому ведёт код.
    @ViewBuilder
    private func confirmation(_ preview: InvitePreview) -> some View {
        Section {
            VStack(spacing: 10) {
                Text("Вас приглашает")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(preview.inviterName)
                    .font(.display(.title, weight: .bold))
                    .foregroundStyle(preview.role.other.accent)
                Text("Если это не ваш партнёр, не подключайтесь.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .listRowBackground(Shared.surface)

        Section {
            LabeledContent("Моё имя") {
                TextField("Имя", text: $name).multilineTextAlignment(.trailing)
            }
        } footer: {
            Text("Ваш цвет в паре — \(preview.role == .teal ? "бирюзовый" : "розовый"). Желания и даты с этого телефона добавятся к общим.")
        }
        .listRowBackground(Shared.surface)

        Section {
            Button(action: join) {
                if isWorking { ProgressView() } else { Text("Подключиться") }
            }
            .buttonStyle(RoleButtonStyle(role: preview.role))
            .disabled(name.trimmed.isEmpty || isWorking)
            Button("Это не мой партнёр") { self.preview = nil }
                .buttonStyle(RoleButtonStyle(role: preview.role, isProminent: false))
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func check() {
        guard cleanCode.count == 8 else { return }
        work {
            let preview = try await app.previewInvite(cleanCode)
            if name.isEmpty { name = preview.yourName }
            self.preview = preview
        }
    }

    private func join() {
        work {
            try await app.join(code: cleanCode, name: name)
            onDone()
        }
    }

    private func work(_ action: @escaping @MainActor () async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do { try await action() } catch { errorMessage = error.userMessage }
        }
    }
}

/// Код приглашения для пары, которая уже создана.
struct InviteScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var invite: Invite?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if let invite {
                    InviteView(
                        invite: invite, partnerName: app.wishlist.couple.partner.name,
                        onRefresh: { Task { await load() } }, onDone: { dismiss() }
                    )
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Код не получен", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Попробовать ещё раз") { Task { await load() } }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Shared.background)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .task { await load() }
        // Партнёр ввёл код: окно больше не нужно.
        .onChange(of: app.link) { _, link in
            if link == .connected { dismiss() }
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            invite = try await app.makeInvite()
        } catch {
            errorMessage = error.userMessage
        }
    }
}

private struct InviteView: View {
    let invite: Invite
    let partnerName: String
    let onRefresh: (() -> Void)?
    let onDone: () -> Void

    @Environment(AppModel.self) private var app
    @State private var copied = false

    var body: some View {
        let couple = app.wishlist.couple
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 8) {
                    Text("Код для \(partnerName)")
                        .font(.display(.title3))
                        .multilineTextAlignment(.center)
                    Text("Партнёр входит в свой аккаунт, выбирает «У меня есть код» и вводит его.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Text(invite.formatted)
                    .font(.system(size: 38, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .card(padding: 26)
                    .accessibilityLabel("Код \(invite.code.map(String.init).joined(separator: " "))")

                Text("Действует до \(invite.expiresAt.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU")))) и срабатывает один раз. Не показывайте его никому, кроме партнёра.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: 10) {
                    ShareLink(item: "Код для нашей пары в «Вишлисте»: \(invite.formatted)") {
                        Label("Отправить код", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(RoleButtonStyle(role: couple.me.role))

                    Button {
                        UIPasteboard.general.string = invite.formatted
                        copied = true
                    } label: {
                        Label(copied ? "Скопировано" : "Скопировать", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(RoleButtonStyle(role: couple.me.role, isProminent: false))
                    .sensoryFeedback(.success, trigger: copied)

                    if let onRefresh {
                        Button("Выдать новый код", action: onRefresh)
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 6)
                    }
                    Button("Готово", action: onDone)
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 6)
                }
            }
            .padding(24)
        }
        .background(Shared.background)
        .navigationTitle("Приглашение")
        .navigationBarTitleDisplayMode(.inline)
    }
}
