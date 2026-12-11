import SwiftUI

/// 書架的一層：書本站在木板上，書名在木板下方。
struct ShelfRow: View {
    let books: [RemoteBook]
    let columns: Int
    let onOpen: (RemoteBook, URL) -> Void
    let onMakeSecret: (RemoteBook) -> Void
    var onNotes: (RemoteBook) -> Void = { _ in }

    private let spacing: CGFloat = 10

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(books) { book in
                    BookCell(book: book, onOpen: onOpen, onMakeSecret: onMakeSecret, onNotes: onNotes)
                        .frame(maxWidth: .infinity)
                }
                fillers
            }
            .padding(.horizontal, 14)

            ShelfPlank()

            HStack(alignment: .top, spacing: spacing) {
                ForEach(books) { book in
                    BookCaption(book: book)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                fillers
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 14)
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
        // 跟 App 圖示一樣的扁平木板：上層木色、下層深色邊
        VStack(spacing: 0) {
            Color(red: 150 / 255, green: 100 / 255, blue: 60 / 255)
                .frame(height: 9)
            Color(red: 110 / 255, green: 70 / 255, blue: 40 / 255)
                .frame(height: 3)
        }
        .padding(.horizontal, 8)
    }
}

private struct BookCaption: View {
    @Environment(LibraryStore.self) private var store
    let book: RemoteBook

    var body: some View {
        VStack(spacing: 2) {
            Text(book.title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(versionText)
                .font(.system(size: 9))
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
