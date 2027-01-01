import SwiftUI

/// Выбор одного из нескольких коротких вариантов. Подложка переезжает к выбранному.
struct ChoiceBar<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var fill = Color.white
        var text = Color.black
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.32)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.display(.subheadline))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isSelected ? option.text : .secondary)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if isSelected {
                                Capsule().fill(option.fill).matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Shared.surface, in: .capsule)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// Чьё это желание.
struct PersonSwitcher: View {
    @Binding var selection: Role
    @Environment(WishlistStore.self) private var store

    var body: some View {
        ChoiceBar(
            options: store.couple.roles.map {
                .init(value: $0, title: store.couple.person($0).name, fill: $0.accent, text: $0.onAccent)
            },
            selection: $selection
        )
    }
}
