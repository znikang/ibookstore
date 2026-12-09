import SwiftUI

/// 書架的一層：書本站在木板上，書名在木板下方。
struct ShelfRow: View {
    let books: [RemoteBook]
    let columns: Int
    let onOpen: (RemoteBook, URL) -> Void
    let onMakeSecret: (RemoteBook) -> Void

    private let spacing: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(books) { book in
                    BookCell(book: book, onOpen: onOpen, onMakeSecret: onMakeSecret)
                        .frame(maxWidth: .infinity)
                }
                fillers
            }
            .padding(.horizontal, 24)

            ShelfPlank()

            HStack(alignment: .top, spacing: spacing) {
                ForEach(books) { book in
                    BookCaption(book: book)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                fillers
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 22)
        }
    }

    /// 最後一層書不滿時補空位，讓每本書寬度一致。
    @ViewBuilder
    private var fillers: some View {
        ForEach(0..<max(0, columns - books.count), id: \.self) { _ in
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
    }
}

struct ShelfPlank: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color(red: 0.62, green: 0.43, blue: 0.26),
                                    Color(red: 0.45, green: 0.29, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
            LinearGradient(colors: [.black.opacity(0.22), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 8)
        }
        .padding(.horizontal, 10)
    }
}

private struct BookCaption: View {
    @Environment(LibraryStore.self) private var store
    let book: RemoteBook

    var body: some View {
        VStack(spacing: 2) {
            Text(book.title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(versionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var versionText: String {
        switch store.status(of: book) {
        case .updateAvailable(let newVersion):
            return "v\(store.downloadedVersion(of: book.id) ?? "?") → v\(newVersion)"
        case .downloaded:
            return "v\(store.downloadedVersion(of: book.id) ?? book.version)"
        default:
            return "v\(book.version)"
        }
    }
}
