import SwiftUI

/// 一本書的筆記：文字筆記、目前版本的便利貼與手寫頁、舊版留下的筆記。
/// 從閱讀器打開時（reader 有值）可以點便利貼／手寫頁跳到那一頁。
struct NotesSheet: View {
    let book: RemoteBook
    let version: String
    var reader: ReaderController? = nil
    var onJump: ((Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var stickies: [Sticky] = []
    @State private var inkPages: [Int] = []
    @State private var oldVersions: [VersionNotes] = []
    @State private var deleteTarget: VersionNotes?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("寫下這本書的重點、心得…")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8).padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                } header: {
                    Text("讀書筆記")
                } footer: {
                    Text("整本書一份，書更新到新版也會保留。")
                }

                Section("便利貼（v\(version)）") {
                    if currentStickies.isEmpty {
                        Text(book.isPDF ? "還沒有便利貼。在閱讀器切到「便利貼」，點頁面就能貼。" : "便利貼只支援 PDF。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(currentStickies) { s in
                        jumpRow(page: s.page) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("第 \(s.page + 1) 頁").font(.caption).foregroundStyle(.secondary)
                                Text(s.text).lineLimit(3)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { currentStickies[$0].id }
                        deleteStickies(ids)
                    }
                }

                if !currentInkPages.isEmpty {
                    Section("手寫（v\(version)）") {
                        ForEach(currentInkPages, id: \.self) { page in
                            jumpRow(page: page) {
                                Label("第 \(page + 1) 頁", systemImage: "pencil.tip")
                            }
                        }
                    }
                }

                if !oldVersions.isEmpty {
                    Section {
                        ForEach(oldVersions) { v in
                            NavigationLink {
                                OldVersionNotes(notes: v)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("v\(v.version)")
                                    Text(summary(v)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("刪除", role: .destructive) { deleteTarget = v }
                            }
                        }
                    } header: {
                        Text("舊版的筆記")
                    } footer: {
                        Text("書更新後，舊版上的手寫和便利貼另外保留，不會搬到新版（頁面內容可能不同）。")
                    }
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("刪除 v\(deleteTarget?.version ?? "") 的所有筆記？", isPresented: deleteBinding, titleVisibility: .visible) {
                Button("刪除", role: .destructive) {
                    if let v = deleteTarget {
                        NoteStore.deleteVersion(bookID: book.id, version: v.version)
                        reload()
                    }
                }
            } message: {
                Text("手寫和便利貼會一起刪除，無法復原。")
            }
        }
        .onAppear {
            text = NoteStore.text(bookID: book.id)
            reload()
            loaded = true
        }
        .onChange(of: text) { _, newValue in
            guard loaded else { return }
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                NoteStore.saveText(newValue, bookID: book.id)
            }
        }
        .onDisappear {
            saveTask?.cancel()
            NoteStore.saveText(text, bookID: book.id)
        }
    }

    // MARK: - 資料

    /// 閱讀器開著時以閱讀器的狀態為準（包含還沒存檔的）
    private var currentStickies: [Sticky] {
        (reader?.stickies ?? stickies).sorted { ($0.page, -$0.y) < ($1.page, -$1.y) }
    }

    private var currentInkPages: [Int] { inkPages }

    private func reload() {
        reader?.saveAll()
        stickies = NoteStore.stickies(bookID: book.id, version: version)
        inkPages = NoteStore.inkPages(bookID: book.id, version: version)
        oldVersions = NoteStore.versions(bookID: book.id).filter { $0.version != version }
    }

    private func deleteStickies(_ ids: [String]) {
        if let reader {
            ids.forEach { reader.deleteSticky(id: $0) }
        } else {
            stickies.removeAll { ids.contains($0.id) }
            NoteStore.saveStickies(stickies, bookID: book.id, version: version)
        }
    }

    private func summary(_ v: VersionNotes) -> String {
        var parts: [String] = []
        if !v.inkPages.isEmpty { parts.append("手寫 \(v.inkPages.count) 頁") }
        if !v.stickies.isEmpty { parts.append("便利貼 \(v.stickies.count) 張") }
        return parts.joined(separator: "、")
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    @ViewBuilder
    private func jumpRow<Content: View>(page: Int, @ViewBuilder content: () -> Content) -> some View {
        if let onJump {
            Button { onJump(page) } label: { content().frame(maxWidth: .infinity, alignment: .leading) }
                .tint(.primary)
        } else {
            content()
        }
    }
}

/// 舊版筆記：便利貼內容可以直接讀；手寫需要舊版書檔，所以只列出頁碼。
private struct OldVersionNotes: View {
    let notes: VersionNotes

    var body: some View {
        List {
            if !notes.stickies.isEmpty {
                Section("便利貼") {
                    ForEach(notes.stickies) { s in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("第 \(s.page + 1) 頁").font(.caption).foregroundStyle(.secondary)
                            Text(s.text)
                        }
                    }
                }
            }
            if !notes.inkPages.isEmpty {
                Section {
                    Text(notes.inkPages.map { "第 \($0 + 1) 頁" }.joined(separator: "、"))
                } header: {
                    Text("有手寫的頁面")
                } footer: {
                    Text("手寫畫在 v\(notes.version) 的頁面上，新版的頁面可能不同，所以不會顯示在新版。")
                }
            }
        }
        .navigationTitle("v\(notes.version) 的筆記")
    }
}
