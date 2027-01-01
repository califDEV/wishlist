import SwiftUI

extension View {
    /// Показывает текст ошибки, пока он не `nil`.
    func errorAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(
            title,
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
