import SwiftUI

/// 書架上的一本書。
/// - 沒下載：封面變暗＋雲朵圖示，點一下開始下載
/// - 下載中：進度圈
/// - 有新版：右上角橘色更新圖示，點圖示更新（點封面仍開啟舊版）
/// - 已下載：點封面開啟
struct BookCell: View {
    @Environment(LibraryStore.self) private var store
    @Environment(SecretVault.self) private var vault

    let book: RemoteBook
    let onOpen: (RemoteBook, URL) -> Void
    let onMakeSecret: (RemoteBook) -> Void
    var onNotes: (RemoteBook) -> Void = { _ in }

    var body: some View {
        let status = store.status(of: book)

        BookCover(book: book)
            .overlay { statusOverlay(status) }
            .overlay(alignment: .topTrailing) { updateBadge(status) }
            .overlay(alignment: .bottomLeading) { secretBadge }
            .contentShape(Rectangle())
            .onTapGesture { tap(status) }
            .contextMenu { menu(status) }
            .animation(.easeInOut(duration: 0.2), value: status)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(book.title))
            .accessibilityHint(Text(accessibilityHint(status)))
    }

    // MARK: - 疊加層

    @ViewBuilder
    private func statusOverlay(_ status: BookStatus) -> some View {
        switch status {
        case .remoteOnly:
            ZStack {
                Color.black.opacity(0.35)
                Image(systemName: "icloud.and.arrow.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Circle())
            }
        case .downloading(let progress):
            ZStack {
                Color.black.opacity(0.45)
                ProgressRing(progress: progress)
            }
        case .downloaded, .updateAvailable:
            EmptyView()
        }
    }

    @ViewBuilder
    private func updateBadge(_ status: BookStatus) -> some View {
        if case .updateAvailable = status {
            Button {
                Task { await store.download(book) }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .orange)
                    .font(.system(size: 28))
                    .background(Circle().fill(.white).padding(2))
                    .shadow(radius: 2, y: 1)
            }
            .buttonStyle(.plain)
            .offset(x: 10, y: -10)
            .accessibilityLabel("更新到新版本")
        }
    }

    @ViewBuilder
    private var secretBadge: some View {
        // 只有家長模式下秘密書才會出現，所以這個標記也只在那時看得到
        if store.isSecret(book) {
            Image(systemName: "lock.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(5)
                .background(Color.orange, in: Circle())
                .padding(6)
        }
    }

    // MARK: - 動作

    private func tap(_ status: BookStatus) {
        vault.touch()   // 有操作就延後家長模式的自動上鎖
        switch status {
        case .remoteOnly:
            Task { await store.download(book) }
        case .downloaded, .updateAvailable:
            if let url = store.fileURL(for: book.id) {
                onOpen(book, url)
            } else {
                Task { await store.download(book) }
            }
        case .downloading:
            break
        }
    }

    @ViewBuilder
    private func menu(_ status: BookStatus) -> some View {
        Section(menuTitle) {
            switch status {
            case .remoteOnly:
                Button("下載", systemImage: "icloud.and.arrow.down") {
                    Task { await store.download(book) }
                }
            case .downloading:
                Label("下載中…", systemImage: "hourglass")
            case .downloaded:
                Button("開啟", systemImage: "book") { tap(status) }
                Button("刪除下載", systemImage: "trash", role: .destructive) {
                    store.removeDownload(id: book.id)
                }
            case .updateAvailable(let version):
                Button("更新到 v\(version)", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await store.download(book) }
                }
                Button("開啟目前版本", systemImage: "book") { tap(status) }
                Button("刪除下載", systemImage: "trash", role: .destructive) {
                    store.removeDownload(id: book.id)
                }
            }
        }
        Section {
            Button("筆記", systemImage: "note.text") { onNotes(book) }
        }
        Section {
            if book.isMarkedSecretByCatalog {
                Label("書單設定為秘密書", systemImage: "lock.fill")
            } else if vault.isLocked(book.id) {
                Button("移出秘密書櫃", systemImage: "lock.open") {
                    withAnimation { vault.setLocked(false, id: book.id) }
                }
            } else {
                Button("移到秘密書櫃", systemImage: "lock") { onMakeSecret(book) }
            }
        }
    }

    private var menuTitle: String {
        [book.title, book.author].compactMap { $0 }.joined(separator: " · ")
    }

    private func accessibilityHint(_ status: BookStatus) -> String {
        switch status {
        case .remoteOnly: return "尚未下載，點兩下下載"
        case .downloading(let p): return "下載中 \(Int(p * 100))%"
        case .downloaded: return "點兩下開啟"
        case .updateAvailable(let v): return "有新版本 v\(v)"
        }
    }
}

struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.3), lineWidth: 4)
            Circle()
                .trim(from: 0, to: max(0.03, progress))
                .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(progress * 100))")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .frame(width: 36, height: 36)
        .animation(.linear(duration: 0.15), value: progress)
    }
}
