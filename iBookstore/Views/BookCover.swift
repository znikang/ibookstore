import SwiftUI

/// 書封：有封面圖就用圖，沒有就自動產生一個跟 App 圖示同風格的扁平色塊封面。
struct BookCover: View {
    let book: RemoteBook

    private let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                ZStack {
                    GeneratedCover(book: book)
                    // 書單有 cover 就蓋在上面；沒有或載入失敗時露出自動封面
                    if let cover = book.cover, let url = URL(string: cover) {
                        CachedCoverImage(url: url, book: book)
                    }
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 1)
    }
}

/// 封面圖不是書本比例（例如 60×60 的方形小圖、App 圖示）時：
/// 不拉伸裁切，把圖放在自動封面的色塊中間，下面寫書名。
struct IconCover: View {
    let image: UIImage
    let book: RemoteBook

    var body: some View {
        let swatch = BookPalette.swatch(for: book.id)
        GeometryReader { geo in
            let side = min(geo.size.width * 0.66, geo.size.height * 0.5)
            ZStack {
                swatch.fill
                VStack(spacing: geo.size.height * 0.06) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    Text(book.title)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(swatch.text)
                        .padding(.horizontal, 6)
                }
            }
        }
    }

    /// 接近 2:3（書本直式）的圖才直接鋪滿封面
    static func isBookShaped(_ image: UIImage) -> Bool {
        let r = image.size.width / max(image.size.height, 1)
        return r > 0.55 && r < 0.8 && image.size.width >= 120
    }
}

/// App 圖示上的六種書本顏色。
enum BookPalette {
    struct Swatch {
        let fill: Color
        let text: Color
    }

    static let swatches: [Swatch] = [
        Swatch(fill: Color(red: 214 / 255, green: 92 / 255, blue: 72 / 255), text: .white),   // 紅
        Swatch(fill: Color(red: 70 / 255, green: 130 / 255, blue: 180 / 255), text: .white),  // 藍
        Swatch(fill: Color(red: 240 / 255, green: 180 / 255, blue: 60 / 255),                 // 黃
               text: Color(red: 0.25, green: 0.18, blue: 0.08)),
        Swatch(fill: Color(red: 90 / 255, green: 160 / 255, blue: 110 / 255), text: .white),  // 綠
        Swatch(fill: Color(red: 150 / 255, green: 100 / 255, blue: 170 / 255), text: .white), // 紫
        Swatch(fill: Color(red: 230 / 255, green: 120 / 255, blue: 150 / 255), text: .white), // 粉
    ]

    /// 依書的 id 固定挑一個顏色（String.hashValue 每次啟動都不同，不能用）。
    static func swatch(for id: String) -> Swatch {
        let seed = id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return swatches[Int(seed % UInt32(swatches.count))]
    }
}

private struct GeneratedCover: View {
    let book: RemoteBook

    var body: some View {
        let swatch = BookPalette.swatch(for: book.id)

        swatch.fill
            .overlay(alignment: .top) {
                // 書腰：一條細色帶，呼應圖示的簡潔線條
                swatch.text.opacity(0.18)
                    .frame(height: 4)
                    .padding(.top, 14)
            }
            .overlay {
                VStack(spacing: 6) {
                    Text(book.title)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .minimumScaleFactor(0.6)
                    if let author = book.author {
                        Text(author)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .opacity(0.85)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .foregroundStyle(swatch.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 24)
            }
    }
}
