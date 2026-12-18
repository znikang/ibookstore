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

    // 改用 Button 取代 .onTapGesture 之後，蘋果這個「從 .contextMenu 選項目，底下主要
    // 動作偶爾也跟著誤觸發一次」的毛病還是會發生——因為 .contextMenu 其實還是接在同一顆
    // Button 上，手勢辨識器沒有真的分開（這是蘋果 SwiftUI 一個很有名、長期沒修好的雷）。
    // 這裡用時間戳記擋掉：只要距離上一次選單動作在 0.6 秒內，tap() 一律忽略，就算系統
    // 真的誤發一次 tap，也不會跑出「開啟 PDF」這種副作用。
    @State private var lastMenuActionAt: Date = .distantPast

    private func markMenuAction() {
        lastMenuActionAt = .now
    }

    var body: some View {
        let status = store.status(of: book)

        // 原本用 .onTapGesture + .contextMenu:iOS 有個已知毛病,從長按選單選項目時,
        // 底下的 .onTapGesture 偶爾也會跟著誤觸發一次(以前「啟動」幾乎瞬間自我重啟砍行程,
        // 看不出來;現在「啟動」會先等下載匯入,這段空檔就讓誤觸發的「開啟 PDF」跳出來)。
        // 改用 Button 當主要點擊,跟 .contextMenu 搭配才不會雙重觸發。updateBadge 自己也是一個
        // Button,不能包在這顆 Button 的 label 裡面(巢狀 Button 外層會把內層點擊吃掉),改成用
        // ZStack 讓兩顆 Button 平行疊放,各自有獨立的點擊區域。
        ZStack(alignment: .topTrailing) {
            Button {
                tap(status)
            } label: {
                BookCover(book: book)
                    .overlay { statusOverlay(status) }
                    .overlay(alignment: .bottomLeading) { secretBadge }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { menu(status) }

            updateBadge(status)
        }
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
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(6)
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
                    .font(.system(size: 20))
                    .background(Circle().fill(.white).padding(2))
                    .shadow(radius: 2, y: 1)
            }
            .buttonStyle(.plain)
            .offset(x: 7, y: -7)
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
                .padding(3)
                .background(Color.orange, in: Circle())
                .padding(4)
        }
    }

    // MARK: - 動作

    private func tap(_ status: BookStatus) {
        guard Date().timeIntervalSince(lastMenuActionAt) > 0.6 else { return }   // 擋掉選單誤觸發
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
                    markMenuAction()
                    Task { await store.download(book) }
                }
            case .downloading:
                Label("下載中…", systemImage: "hourglass")
            case .downloaded:
                Button("開啟", systemImage: "book") { markMenuAction(); tap(status) }
                Button("刪除下載", systemImage: "trash", role: .destructive) {
                    markMenuAction()
                    store.removeDownload(id: book.id)
                }
            case .updateAvailable(let version):
                Button("更新到 v\(version)", systemImage: "arrow.triangle.2.circlepath") {
                    markMenuAction()
                    Task { await store.download(book) }
                }
                Button("開啟目前版本", systemImage: "book") { markMenuAction(); tap(status) }
                Button("刪除下載", systemImage: "trash", role: .destructive) {
                    markMenuAction()
                    store.removeDownload(id: book.id)
                }
            }
        }
        Section {
            Button("筆記", systemImage: "note.text") { markMenuAction(); onNotes(book) }
        }

        Section {
            if book.isMarkedSecretByCatalog {
                Label("書單設定為秘密書", systemImage: "lock.fill")
            } else if vault.isLocked(book.id) {
                Button("移出秘密書櫃", systemImage: "lock.open") {
                    markMenuAction()
                    withAnimation { vault.setLocked(false, id: book.id) }
                }
            } else {
                Button("移到秘密書櫃", systemImage: "lock") { markMenuAction(); onMakeSecret(book) }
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
            Circle().stroke(.white.opacity(0.3), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.03, progress))
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(progress * 100))")
                .font(.system(size: 8, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .frame(width: 26, height: 26)
        .animation(.linear(duration: 0.15), value: progress)
    }
}
