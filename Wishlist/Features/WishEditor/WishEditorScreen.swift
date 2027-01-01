import SwiftUI

struct WishEditorScreen: View {
    enum Mode {
        case create(Role)
        case edit(Wish)
    }

    let mode: Mode
    /// Сообщает, в чей список попало желание.
    var onSaved: (Role) -> Void = { _ in }

    @Environment(WishlistStore.self) private var store
    @AppStorage("defaultCurrency") private var defaultCurrency = Currency.rub

    var body: some View {
        // Форма создаётся, когда уже известны владелец и валюта.
        switch mode {
        case .create(let role):
            WishEditorForm(
                draft: WishDraft(ownerID: store.couple.person(role).id, currency: defaultCurrency),
                original: nil,
                onSaved: onSaved
            )
        case .edit(let wish):
            WishEditorForm(
                draft: WishDraft(editing: wish, defaultCurrency: defaultCurrency),
                original: wish,
                onSaved: onSaved
            )
        }
    }
}

private struct WishEditorForm: View {
    let original: Wish?
    let onSaved: (Role) -> Void

    @Environment(WishlistStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("defaultCurrency") private var defaultCurrency = Currency.rub

    @State private var draft: WishDraft
    @State private var initialDraft: WishDraft
    @State private var isImportingPhotos = false
    @State private var isSaving = false
    @State private var isConfirmingDiscard = false
    @State private var errorMessage: String?
    /// Поля, которые уже покинули: их ошибки можно показывать, не дожидаясь сохранения.
    @State private var visited: Set<WishDraft.Field> = []
    @State private var failedAttempts = 0
    @FocusState private var focus: WishDraft.Field?

    init(draft: WishDraft, original: Wish?, onSaved: @escaping (Role) -> Void) {
        self.original = original
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
        _initialDraft = State(initialValue: draft)
    }

    private var role: Role { store.couple.role(of: draft.ownerID) }
    private var hasChanges: Bool { draft != initialDraft }

    private var owner: Binding<Role> {
        Binding(get: { role }, set: { draft.ownerID = store.couple.person($0).id })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PersonSwitcher(selection: owner)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    field(.title) {
                        TextField("Что хочется", text: $draft.title, axis: .vertical)
                            .font(.display(.title3))
                    }
                    field(.price) {
                        HStack {
                            TextField("Цена", text: $draft.priceText)
                                .keyboardType(.decimalPad)
                            Picker("Валюта", selection: $draft.currency) {
                                ForEach(Currency.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    Toggle("Очень хочу", isOn: $draft.isTopWish.animation(.snappy))
                        .tint(role.accent)
                }
                .listRowBackground(Shared.surface)

                Section {
                    PhotoStrip(photos: $draft.photos, isImporting: $isImportingPhotos, errorMessage: $errorMessage)
                }
                .listRowBackground(Shared.surface)

                Section("Где купить") {
                    ForEach($draft.links) { $link in
                        field(.link(link.id)) { linkField($link) }
                    }
                    Button("Добавить ещё ссылку", systemImage: "plus") {
                        let link = WishDraft.Link()
                        withAnimation(.snappy) { draft.links.append(link) }
                        focus = .link(link.id)
                    }
                }
                .listRowBackground(Shared.surface)

                Section("Описание") {
                    TextField("Размер, цвет, модель", text: $draft.note, axis: .vertical)
                        .lineLimit(3...)
                        .focused($focus, equals: .note)
                }
                .listRowBackground(Shared.surface)
            }
            .disabled(isSaving)
            .scrollContentBackground(.hidden)
            .background(Shared.background)
            .navigationTitle(original == nil ? "Новое желание" : "Изменить желание")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar { toolbar }
            .onChange(of: focus) { old, _ in
                guard let old else { return }
                withAnimation(.snappy) { _ = visited.insert(old) }
            }
            .alert("Закрыть без сохранения?", isPresented: $isConfirmingDiscard) {
                Button("Не сохранять", role: .destructive) { dismiss() }
                Button("Продолжить", role: .cancel) {}
            }
            .errorAlert("Не получилось", message: $errorMessage)
        }
        .tint(role.accent)
        .interactiveDismissDisabled(hasChanges || isSaving)
        .sensoryFeedback(.error, trigger: failedAttempts)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Отмена") {
                if hasChanges { isConfirmingDiscard = true } else { dismiss() }
            }
            .disabled(isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
            } else {
                Button(original == nil ? "Добавить" : "Сохранить", action: save)
                    .disabled(isImportingPhotos)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Готово") { focus = nil }
        }
    }

    /// Поле и, если нужно, ошибка прямо под ним.
    private func field(_ field: WishDraft.Field, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content().focused($focus, equals: field)
            if let error = visibleError(field) {
                // Не Label: форма отодвинула бы его текст вправо, как у строки со значком.
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                    Text(error.localizedDescription)
                }
                .font(.footnote)
                .foregroundStyle(.red)
                .transition(.opacity)
            }
        }
    }

    private func visibleError(_ field: WishDraft.Field) -> WishDraft.ValidationError? {
        let wasLeft = visited.contains(field) && focus != field && field != .title
        guard failedAttempts > 0 || wasLeft else { return nil }
        return draft.errors.first { $0.field == field }?.error
    }

    private func linkField(_ link: Binding<WishDraft.Link>) -> some View {
        HStack {
            TextField("Ссылка на товар или магазин", text: link.text)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if draft.links.count > 1 {
                Button("Убрать ссылку", systemImage: "minus.circle.fill") {
                    let id = link.wrappedValue.id
                    withAnimation(.snappy) { draft.links.removeAll { $0.id == id } }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        if let invalid = draft.errors.first {
            withAnimation(.snappy) { failedAttempts += 1 }
            focus = invalid.field
            return
        }
        focus = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await store.save(draft, replacing: original)
                defaultCurrency = draft.currency
                onSaved(role)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
