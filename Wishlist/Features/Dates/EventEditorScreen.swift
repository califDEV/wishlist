import SwiftUI

/// Новая памятная дата или правка существующей.
struct EventEditorScreen: View {
    let original: CoupleEvent?

    @Environment(WishlistStore.self) private var store
    @Environment(EventStore.self) private var events
    @Environment(\.dismiss) private var dismiss

    @State private var kind: CoupleEvent.Kind
    @State private var title: String
    @State private var note: String
    @State private var date: Date
    @State private var repeatsYearly: Bool
    @State private var personID: UUID?
    @State private var imageID: UUID?
    @State private var newPhoto: Data?
    @State private var preview: UIImage?

    @State private var isPickingPhoto = false
    @State private var isSaving = false
    @State private var isConfirmingDelete = false
    @State private var errorMessage: String?

    init(original: CoupleEvent?) {
        self.original = original
        _kind = State(initialValue: original?.kind ?? .other)
        _title = State(initialValue: original?.title ?? "")
        _note = State(initialValue: original?.note ?? "")
        _date = State(initialValue: original?.day.date() ?? .now)
        _repeatsYearly = State(initialValue: original?.repeatsYearly ?? true)
        _personID = State(initialValue: original?.personID)
        _imageID = State(initialValue: original?.imageID)
    }

    private var hasPhoto: Bool { newPhoto != nil || imageID != nil }

    var body: some View {
        let couple = store.couple
        NavigationStack {
            Form {
                Section {
                    Picker("Что за день", selection: $kind) {
                        ForEach(CoupleEvent.Kind.selectable) { kind in
                            Label(kind.title, systemImage: kind.symbol).tag(kind)
                        }
                    }
                    if kind == .birthday {
                        Picker("Чей", selection: $personID) {
                            Text(couple.me.name).tag(UUID?.some(couple.me.id))
                            Text(couple.partner.name).tag(UUID?.some(couple.partner.id))
                        }
                    }
                    TextField("Название", text: $title)
                        .font(.display(.headline))
                }
                .listRowBackground(Shared.surface)

                Section {
                    DatePicker("Дата", selection: $date, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                    Toggle("Каждый год", isOn: $repeatsYearly)
                } footer: {
                    Text(repeatsYearly ? "Будет напоминать каждый год в этот день." : "Разовое событие: после этого дня уйдёт в «Уже было».")
                }
                .listRowBackground(Shared.surface)

                Section("Описание") {
                    TextField("Что хочется запомнить", text: $note, axis: .vertical)
                        .lineLimit(3...)
                }
                .listRowBackground(Shared.surface)

                Section("Фотография") {
                    if hasPhoto {
                        Shared.wash
                            .frame(height: 180)
                            .overlay {
                                if let preview {
                                    Image(uiImage: preview).resizable().scaledToFill()
                                } else if let imageID {
                                    StoredImage(id: imageID, maxPixels: 1000)
                                }
                            }
                            .clipShape(.rect(cornerRadius: 12))
                            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                        Button("Убрать фото", role: .destructive) {
                            newPhoto = nil
                            preview = nil
                            imageID = nil
                        }
                    }
                    Button(hasPhoto ? "Выбрать другое" : "Добавить фото", systemImage: "photo") { isPickingPhoto = true }
                }
                .listRowBackground(Shared.surface)

                if original != nil {
                    Section {
                        Button("Удалить дату", role: .destructive) { isConfirmingDelete = true }
                    }
                    .listRowBackground(Shared.surface)
                }
            }
            .disabled(isSaving)
            .scrollContentBackground(.hidden)
            .background(Shared.background)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(original == nil ? "Новая дата" : "Изменить дату")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(original == nil ? "Добавить" : "Сохранить", action: save)
                            .disabled(title.trimmed.isEmpty)
                    }
                }
            }
            .photoPicker(isPresented: $isPickingPhoto) { data in
                newPhoto = data
                Task { preview = await ImageResizer.image(from: data, maxPixels: 1000) }
            }
            .onChange(of: kind, initial: true) { old, new in
                // Название подсказываем сами, пока человек не написал своё.
                if title.trimmed.isEmpty || title == suggestedTitle(old, couple: couple) {
                    title = suggestedTitle(new, couple: couple)
                }
                if new == .birthday, personID == nil { personID = couple.partner.id }
            }
            .onChange(of: personID) { old, _ in
                guard kind == .birthday else { return }
                let previous = "День рождения: \(couple.person(id: old ?? couple.partner.id)?.name ?? "")"
                if title.trimmed.isEmpty || title == previous { title = suggestedTitle(.birthday, couple: couple) }
            }
            .alert("Удалить дату?", isPresented: $isConfirmingDelete) {
                Button("Удалить", role: .destructive, action: delete)
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("«\(title)» исчезнет у вас обоих.")
            }
            .errorAlert("Не получилось", message: $errorMessage)
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func suggestedTitle(_ kind: CoupleEvent.Kind, couple: Couple) -> String {
        switch kind {
        case .birthday: "День рождения: \(couple.person(id: personID ?? couple.partner.id)?.name ?? "")"
        case .firstDate: "Первое свидание"
        case .anniversary: "Годовщина"
        case .other, .relationshipStart: ""
        }
    }

    private func save() {
        isSaving = true
        let event = CoupleEvent(
            id: original?.id ?? UUID(),
            kind: kind,
            title: title.trimmed,
            note: note.trimmed,
            day: Day(date),
            repeatsYearly: repeatsYearly,
            personID: kind == .birthday ? personID : nil,
            imageID: imageID,
            createdAt: original?.createdAt ?? .now,
            updatedAt: .now
        )
        Task {
            defer { isSaving = false }
            do {
                try await events.save(event, newPhoto: newPhoto)
                dismiss()
            } catch {
                errorMessage = error.userMessage
            }
        }
    }

    private func delete() {
        guard let original else { return }
        Task {
            do {
                try await events.delete(original)
                dismiss()
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}
