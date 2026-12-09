import SwiftUI

/// 書封：有封面圖就用圖，沒有就依書名自動產生一個有顏色的封面。
struct BookCover: View {
    let book: RemoteBook

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2,
                               bottomTrailingRadius: 6, topTrailingRadius: 6)
    }

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                ZStack {
                    GeneratedCover(book: book)
                    if let cover = book.cover, let url = URL(string: cover) {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            }
                        }
                    }
                }
            }
            .clipShape(shape)
            .overlay(alignment: .leading) {
                // 書背的立體感
                LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.12), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 10)
                    .clipShape(shape)
            }
            .shadow(color: .black.opacity(0.25), radius: 3, x: 2, y: 2)
    }
}

private struct GeneratedCover: View {
    let book: RemoteBook

    /// 穩定的雜湊（String.hashValue 每次啟動都不同，不能用）。
    private var hue: Double {
        let seed = book.id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Double(seed % 360) / 360
    }

    var body: some View {
        LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.78),
                                Color(hue: hue, saturation: 0.7, brightness: 0.45)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                VStack(spacing: 6) {
                    Text(book.title)
                        .font(.system(size: 14, weight: .bold, design: .serif))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .minimumScaleFactor(0.6)
                    Rectangle()
                        .fill(.white.opacity(0.6))
                        .frame(width: 22, height: 1)
                    if let author = book.author {
                        Text(author)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
    }
}
