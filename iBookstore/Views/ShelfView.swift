import SwiftUI
import QuickLook

struct ShelfView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(SecretVault.self) private var vault
    @Environment(AppUpdateChecker.self) private var updater
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var scrollID: String? = nil
    @State private var previewURL: URL? = nil
    @State private var showSettings = false
    @State private var showUnlock = false
    @State private var showPasswordSetup = false
    @State private var pendingSecretBookID: String? = nil
    @State private var previewBook: RemoteBook? = nil
    @State private var openSettingsAfterUnlock = false
    @State private var incomingCatalog: String? = nil
    @State private var showCatalogConfirm = false
    @State private var confirmCatalogAfterUnlock = false
    @State private var reader: ReaderItem? = nil
    @State private var notesBook: RemoteBook? = nil
    @State private var hiddenCategories: Set<String> = []

    private var columns: Int { sizeClass == .regular ? 10 : 6 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if vault.isUnlocked { ParentModeBanner() }
                CategoryBar(sections: store.sections, hidden: hiddenCategories,
                            onToggle: { id in
                                withAnimation(.snappy) {
                                    if hiddenCategories.contains(id) { hiddenCategories.remove(id) }
                                    else { hiddenCategories.insert(id) }
                                }
                            },
                            onShowAll: { withAnimation(.snappy) { hiddenCategories.removeAll() } })
                Divider()
                shelf
                    .alert("I我家書架 有新版本", isPresented: updatePromptBinding, presenting: updater.available) { release in
                        Button("前往更新") { openURL(release.storeURL) }
                        Button("稍後提醒") { updater.remindLater() }
                        Button("略過這個版本", role: .cancel) { updater.skipCurrentRelease() }
                    } message: { release in
                        Text(updateMessage(release))
                    }
            }
            // 掃 QR Code 打開 App 時，先確認再換書單
            .alert("更換書單？", isPresented: $showCatalogConfirm, presenting: incomingCatalog) { catalog in
                Button("更換") {
                    store.setCatalogURL(catalog)
                    Task { await store.sync() }
                }
                Button("取消", role: .cancel) {}
            } message: { catalog in
                Text("要把書單換成：\n\(catalog)\n\n已下載的書會保留。")
            }
            .background(Color("ShelfBackground"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task {
                async let books: Void = store.sync()
                async let update: Void = updater.check()
                _ = await (books, update)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environment(updater)
                    .environment(store)
                    .environment(vault)
            }
            .sheet(isPresented: $showUnlock, onDismiss: {
                if openSettingsAfterUnlock && vault.isUnlocked { showSettings = true }
                openSettingsAfterUnlock = false
                if confirmCatalogAfterUnlock {
                    confirmCatalogAfterUnlock = false
                    if vault.isUnlocked { showCatalogConfirm = true } else { incomingCatalog = nil }
                }
            }) {
                SecretUnlockView(mode: vault.hasPassword ? .unlock : .setup)
                    .environment(vault)
            }
            .sheet(isPresented: $showPasswordSetup, onDismiss: lockPendingBook) {
                SecretUnlockView(mode: .setup)
                    .environment(vault)
            }
            .quickLookPreview($previewURL)
            // PDF 用自己的閱讀器（可以手寫、貼便利貼）
            .fullScreenCover(item: $reader) { item in
                PDFReaderView(item: item)
            }
            .sheet(item: $notesBook) { book in
                NotesSheet(book: book, version: store.downloadedVersion(of: book.id) ?? book.version)
            }
            .alert("發生錯誤", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.errorMessage ?? "")
            }

            .onChange(of: scrollID) { _, _ in vault.touch() }
            .onChange(of: vault.isUnlocked) { _, unlocked in
                guard !unlocked else { return }
                // 上鎖時：關掉正在看的秘密書，也關掉設定頁
                if let book = previewBook, store.isSecret(book) { previewURL = nil }
                if let item = reader, store.isSecret(item.book) { reader = nil }
                if let book = notesBook, store.isSecret(book) { notesBook = nil }
                if vault.hasPassword { showSettings = false }
            }
            .onOpenURL(perform: handleOpenURL)
            .onChange(of: previewURL) { _, url in
                if url == nil { previewBook = nil }
                vault.pausesAutoLock = url != nil || reader != nil
            }
            .onChange(of: reader) { _, item in
                vault.pausesAutoLock = item != nil || previewURL != nil
            }
        }
    }

    // MARK: - 書架

    private var shelf: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if store.sections.isEmpty {
                    emptyState
                }
                ForEach(visibleSections) { section in
                    SectionHeader(title: section.name, count: section.books.count)
                        .id(Self.headerID(section.id))
                    ForEach(Array(rows(of: section.books).enumerated()), id: \.offset) { index, row in
                        ShelfRow(books: row, columns: columns, onOpen: open, onMakeSecret: makeSecret, onNotes: { notesBook = $0 })
                            .id(Self.rowID(section.id, index))
                    }
                }
                // 讓最後一個分類也能捲到頂端
                Color.clear.frame(height: 240)
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollID, anchor: .top)
        .refreshable { await store.sync() }
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.isSyncing {
            ProgressView("同步書單中…")
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
        } else {
            ContentUnavailableView {
                Label("書架是空的", systemImage: "books.vertical")
            } description: {
                Text("下拉重新同步，或到設定頁更換遠端書單網址。")
            } actions: {
                Button("開啟設定") { showSettings = true }
            }
            .padding(.top, 80)
        }
    }

    // MARK: - 工具列

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text("I我家書架").font(.headline)
                if store.isSyncing {
                    Text("同步中…").font(.caption2).foregroundStyle(.secondary)
                } else if let last = store.lastSync {
                    Text("更新於 \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            // 隱藏入口：長按標題 1 秒叫出密碼框。畫面上沒有任何提示。
            .onLongPressGesture(minimumDuration: 1) {
                if !vault.isUnlocked { showUnlock = true }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if vault.hasPassword && !vault.isUnlocked {
                    openSettingsAfterUnlock = true
                    showUnlock = true   // 設了家長密碼後，設定頁要先解鎖
                } else {
                    showSettings = true
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("設定")
        }
    }

    // MARK: - 動作

    private func open(_ book: RemoteBook, _ url: URL) {
        previewBook = book
        if book.isPDF || url.pathExtension.lowercased() == "pdf" {
            reader = ReaderItem(book: book, fileURL: url, version: store.downloadedVersion(of: book.id) ?? book.version)
        } else {
            previewURL = url
        }
    }

    /// 相機 App 掃到 ibookstore://setup?catalog=... 會打開 App 並走到這裡。
    private func handleOpenURL(_ url: URL) {
        guard let catalog = SetupLink.catalogURL(from: url) else {
            store.errorMessage = "這個 QR Code 不是 I我家書架 的書單設定。"
            return
        }
        if catalog == store.catalogURLString {
            Task { await store.sync() }
            return
        }
        showSettings = false
        previewURL = nil
        reader = nil
        incomingCatalog = catalog
        if vault.hasPassword && !vault.isUnlocked {
            // 有家長密碼時要先解鎖，小孩不能自己換書單
            confirmCatalogAfterUnlock = true
            showUnlock = true
        } else {
            showCatalogConfirm = true
        }
    }

    private func makeSecret(_ book: RemoteBook) {
        if vault.hasPassword {
            withAnimation { vault.setLocked(true, id: book.id) }
        } else {
            pendingSecretBookID = book.id
            showPasswordSetup = true
        }
    }

    private func lockPendingBook() {
        guard let id = pendingSecretBookID else { return }
        pendingSecretBookID = nil
        if vault.hasPassword { vault.setLocked(true, id: id) }
    }

    private var updatePromptBinding: Binding<Bool> {
        Binding(get: { updater.showPrompt && updater.available != nil },
                set: { updater.showPrompt = $0 })
    }

    private func updateMessage(_ release: AppUpdateChecker.Release) -> String {
        var text = "新版 \(release.version) 已推出（目前是 \(updater.currentVersion)）。"
        if let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            text += "\n\n" + (notes.count > 300 ? String(notes.prefix(300)) + "…" : notes)
        }
        return text
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } })
    }


    // MARK: - 捲動位置 ↔ 分類

    private static func headerID(_ section: String) -> String { "h\u{1F}\(section)" }
    private static func rowID(_ section: String, _ index: Int) -> String { "r\u{1F}\(section)\u{1F}\(index)" }

    /// 目前捲到哪個分類，用來高亮上方的分類標籤。
    /// 扣掉被使用者隱藏的分類後,實際顯示在書架上的區塊。
    private var visibleSections: [ShelfSection] {
        store.sections.filter { !hiddenCategories.contains($0.id) }
    }

    private func rows(of books: [RemoteBook]) -> [[RemoteBook]] {
        stride(from: 0, to: books.count, by: columns).map {
            Array(books[$0..<min($0 + columns, books.count)])
        }
    }
}

// MARK: - 子元件

private struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            Text("\(count) 本").font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// 家長模式提示條：提醒目前秘密書是看得到的，點一下立刻上鎖。
private struct ParentModeBanner: View {
    @Environment(SecretVault.self) private var vault

    var body: some View {
        Button {
            withAnimation { vault.lock() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "lock.open.fill")
                Text("家長模式：秘密書目前可見")
                Spacer()
                Text("點此上鎖").fontWeight(.semibold)
            }
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.orange)
        }
        .buttonStyle(.plain)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

#Preview {
    let vault = SecretVault()
    return ShelfView()
        .environment(LibraryStore(vault: vault))
        .environment(vault)
        .environment(AppUpdateChecker())
}
