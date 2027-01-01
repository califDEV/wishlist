import SwiftUI
import UIKit

/// У каждого из двоих свой цвет. Он появляется только там, где речь о человеке:
/// всё остальное чёрное, белое и серое.
extension Role {
    var accent: Color {
        switch self {
        case .teal: Color(hex: 0x6FE3D4)
        case .pink: Color(hex: 0xFF9DBD)
        }
    }

    /// Текст и значки поверх `accent`.
    var onAccent: Color {
        switch self {
        case .teal: Color(hex: 0x04211E)
        case .pink: Color(hex: 0x33091A)
        }
    }

    /// Приглушённый цвет человека: подложка без фото, чужие сообщения, неглавные кнопки.
    var wash: Color {
        switch self {
        case .teal: Color(hex: 0x12302C)
        case .pink: Color(hex: 0x391B27)
        }
    }
}

enum Shared {
    static let background = Color.black
    /// Строки форм и редкие блоки, которым нужна граница.
    static let surface = Color(hex: 0x161618)
    /// Поля ввода и переключатели.
    static let wash = Color(hex: 0x232326)
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255
        )
    }
}

extension Font {
    /// Заголовки, имена и числа. Скруглённый системный шрифт: он же стоит во всём приложении.
    static func display(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}

/// Главная кнопка экрана. `isProminent: false` для действия, которое отменяет сделанное.
struct RoleButtonStyle: ButtonStyle {
    let role: Role
    var isProminent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.display(.headline))
            .foregroundStyle(isProminent ? role.onAccent : role.accent)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(isProminent ? role.accent : role.wash, in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// Строка или карточка, на которую можно нажать: чуть гаснет под пальцем.
struct SoftPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

extension View {
    /// Блок с границей. Нужен редко: обычно хватает отступов.
    func card(padding: CGFloat = 20) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Shared.surface, in: .rect(cornerRadius: 26))
    }

    /// Кнопка внизу экрана. Содержимое под ней мягко уходит в фон.
    func bottomAction(@ViewBuilder button: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            button()
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 8)
                .background {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .center)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
        }
    }

    /// Круглая кнопка «добавить» под большим пальцем.
    func floatingAdd(_ title: String, role: Role, zoomIn namespace: Namespace.ID, action: @escaping () -> Void) -> some View {
        overlay(alignment: .bottomTrailing) {
            Button(action: action) {
                Image(systemName: "plus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(role.onAccent)
                    .frame(width: 60, height: 60)
                    .background(role.accent, in: .circle)
            }
            .buttonStyle(SoftPressStyle())
            .accessibilityLabel(title)
            .zoomSource(id: "add", in: namespace)
            .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
            .padding(20)
            .animation(.smooth, value: role)
        }
    }

    /// Откуда «вырастает» экран. До iOS 18 работает обычный переход.
    @ViewBuilder
    func zoomSource(id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination(id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
