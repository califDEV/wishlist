import SwiftUI

/// Обложка желания: фото, а без него — само название на цвете владельца.
struct WishCover: View {
    let wish: Wish
    let role: Role
    var cornerRadius: CGFloat = 22
    var titleStyle = Font.TextStyle.title3

    var body: some View {
        (wish.imageIDs.isEmpty ? role.wash : Shared.surface)
            .aspectRatio(4 / 5, contentMode: .fit)
            .overlay {
                if let id = wish.imageIDs.first { StoredImage(id: id, maxPixels: 700).allowsHitTesting(false) }
            }
            .overlay(alignment: .bottomLeading) {
                if wish.imageIDs.isEmpty {
                    Text(wish.title)
                        .font(.display(titleStyle))
                        .foregroundStyle(role.accent)
                        .multilineTextAlignment(.leading)
                        .lineLimit(5)
                        .minimumScaleFactor(0.7)
                        .padding(16)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay(alignment: .topTrailing) {
                if wish.isTopWish {
                    Image(systemName: "heart.fill")
                        .font(.footnote)
                        .foregroundStyle(role.accent)
                        .padding(9)
                        .background(.black.opacity(0.55), in: .circle)
                        .padding(8)
                        .accessibilityLabel("Очень хочу")
                }
            }
    }
}
