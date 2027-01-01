import SwiftUI

/// Двое: два круга света, которые пересекаются. Внутри общее фото, а без него — аватарки или первые буквы имён.
/// При появлении круги сходятся. Кто сейчас в сети, у того свет ярче.
struct CoupleLights: View {
    let couple: Couple
    var diameter: CGFloat = 216

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTogether = false

    private var shift: CGFloat { diameter * 0.29 }

    var body: some View {
        let offset = isTogether || reduceMotion ? shift : shift * 1.9
        ZStack {
            glow(couple.me, x: -offset)
            glow(couple.partner, x: offset)

            if let id = couple.photoID {
                StoredImage(id: id, maxPixels: 1200)
                    .frame(width: diameter + shift * 2, height: diameter)
                    .mask {
                        ZStack {
                            Circle().frame(width: diameter).offset(x: -offset)
                            Circle().frame(width: diameter).offset(x: offset)
                        }
                    }
                    .allowsHitTesting(false)
            } else {
                initial(couple.me, x: -offset * 1.25)
                initial(couple.partner, x: offset * 1.25)
            }

            rim(couple.me, x: -offset)
            rim(couple.partner, x: offset)
        }
        .frame(maxWidth: .infinity)
        .frame(height: diameter)
        .onAppear {
            guard !isTogether else { return }
            withAnimation(.spring(duration: 1.2, bounce: 0.18).delay(0.1)) { isTogether = true }
        }
        .accessibilityElement()
        .accessibilityLabel("\(couple.me.name) и \(couple.partner.name)")
    }

    private func isBright(_ person: Person) -> Bool {
        person.id == couple.me.id || person.isOnline()
    }

    /// Свет, который выходит за край круга.
    private func glow(_ person: Person, x: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(
                colors: [person.role.accent.opacity(isBright(person) ? 0.42 : 0.2), .clear],
                center: .center, startRadius: diameter * 0.3, endRadius: diameter * 0.78
            ))
            .frame(width: diameter * 1.56, height: diameter * 1.56)
            .offset(x: x)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }

    private func rim(_ person: Person, x: CGFloat) -> some View {
        Circle()
            .strokeBorder(person.role.accent.opacity(isBright(person) ? 0.95 : 0.55), lineWidth: 2)
            .frame(width: diameter, height: diameter)
            .offset(x: x)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }

    /// Без общего фото в каждом круге свой человек: аватарка или первая буква имени.
    @ViewBuilder
    private func initial(_ person: Person, x: CGFloat) -> some View {
        if person.avatarID != nil {
            PersonBadge(person: person, size: diameter * 0.46)
                .offset(x: x * 1.12)
        } else {
            Text(person.name.prefix(1).uppercased())
                .font(.system(size: diameter * 0.3, weight: .medium, design: .rounded))
                .foregroundStyle(person.role.accent)
                .offset(x: x)
        }
    }
}
