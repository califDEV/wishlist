import SwiftUI

/// Вход в аккаунт или создание нового.
struct AccountScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var mode = Mode.signIn
    @State private var email = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var confirmationNotice = false
    @FocusState private var focus: Field?

    private enum Mode: String, CaseIterable, Identifiable {
        case signIn = "Вход"
        case signUp = "Новый аккаунт"
        var id: Self { self }
    }

    private enum Field { case email, password }

    private var canSubmit: Bool {
        email.contains("@") && password.count >= 6 && !isWorking
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Режим", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    TextField("Почта", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Пароль", text: $password)
                        .textContentType(mode == .signIn ? .password : .newPassword)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(submit)
                } footer: {
                    Text(mode == .signIn
                        ? "У каждого из вас свой аккаунт. Пароль хранится только на сервере и в связке ключей iPhone."
                        : "Пароль — не короче 6 символов. Аккаунт нужен, чтобы в вашу пару не попал никто посторонний.")
                }
                .listRowBackground(Shared.surface)

                Section {
                    Button(action: submit) {
                        if isWorking {
                            ProgressView()
                        } else {
                            Text(mode == .signIn ? "Войти" : "Создать аккаунт")
                        }
                    }
                    .buttonStyle(RoleButtonStyle(role: app.wishlist.couple.me.role))
                    .disabled(!canSubmit)
                    .opacity(canSubmit || isWorking ? 1 : 0.5)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .scrollContentBackground(.hidden)
            .background(Shared.background)
            .navigationTitle("Аккаунт")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .errorAlert("Не получилось", message: $errorMessage)
            .alert("Подтвердите почту", isPresented: $confirmationNotice) {
                Button("Понятно") { mode = .signIn }
            } message: {
                Text("Мы отправили письмо на \(email.trimmed). Откройте ссылку из него, вернитесь сюда и войдите.")
            }
        }
        .interactiveDismissDisabled(isWorking)
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                switch mode {
                case .signIn:
                    try await app.signIn(email: email, password: password)
                    dismiss()
                case .signUp:
                    if try await app.signUp(email: email, password: password) {
                        confirmationNotice = true
                    } else {
                        dismiss()
                    }
                }
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}
