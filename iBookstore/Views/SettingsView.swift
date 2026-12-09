import SwiftUI

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(SecretVault.self) private var vault
    @Environment(AppUpdateChecker.self) private var updater
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var showPasswordSheet = false
    @State private var showRemovePassword = false
    @State private var confirmClear = false
    @State private var showScanner = false
    @State private var scanMessage: String? = nil

    private var urlChanged: Bool {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines) != store.catalogURLString
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/books.json", text: $urlText, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Button(urlChanged ? "儲存並同步" : "立即同步") {
                        store.setCatalogURL(urlText)
                        Task { await store.sync() }
                    }
                    .disabled(store.isSyncing || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button {
                        showScanner = true
                    } label: {
                        Label("掃描 QR Code 設定", systemImage: "qrcode.viewfinder")
                    }
                    if let scanMessage {
                        Text(scanMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if urlText != LibraryStore.defaultCatalogURL {
                        Button("還原為範例書單") { urlText = LibraryStore.defaultCatalogURL }
                    }
                } header: {
                    Text("遠端書單網址")
                } footer: {
                    Text("書單是一個 JSON 檔，可放在 GitHub、網站或任何 https 位置。用書單後台的話，後台的「設定卡」有 QR Code，用 iPhone 相機一掃就設定好。")
                }

                Section("狀態") {
                    LabeledContent("書單名稱", value: store.catalog?.name ?? "—")
                    LabeledContent("上次同步") {
                        if store.isSyncing {
                            ProgressView()
                        } else {
                            Text(store.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "尚未同步")
                        }
                    }
                    LabeledContent("書籍", value: "\(store.visibleBooks.count) 本")
                    LabeledContent("已下載", value: "\(store.downloadedVisibleCount) 本")
                }

                Section {
                    Button(vault.hasPassword ? "變更家長密碼" : "設定家長密碼") {
                        showPasswordSheet = true
                    }
                    if vault.hasPassword {
                        Button("移除家長密碼", role: .destructive) {
                            showRemovePassword = true
                        }
                    }
                    if vault.isUnlocked {
                        Button("立即上鎖") {
                            vault.lock()
                            dismiss()
                        }
                    }
                } header: {
                    Text("秘密書櫃")
                } footer: {
                    Text(vault.hasPassword
                         ? "在書上長按可移入或移出秘密書櫃。要看秘密書時，點右上角齒輪輸入密碼，或在「I我家書架」標題上長按 1 秒。App 切到背景或閒置 5 分鐘會自動上鎖。"
                         : "設定密碼後，可以把不適合小孩看的書藏起來，沒輸入密碼時完全看不到。設定頁也會一起上鎖。")
                }

                Section {
                    LabeledContent("App 版本", value: updater.currentVersion)
                    if let release = updater.available {
                        Button {
                            openURL(release.storeURL)
                        } label: {
                            Label("更新到 \(release.version)", systemImage: "arrow.down.app")
                        }
                    } else {
                        Button {
                            Task { await updater.check(userInitiated: true) }
                        } label: {
                            HStack {
                                Text("檢查更新")
                                Spacer()
                                if updater.isChecking { ProgressView() }
                            }
                        }
                        .disabled(updater.isChecking)
                    }
                    if let result = updater.lastResult, updater.available == nil {
                        Text(result)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("關於")
                }

                Section {
                    Button("刪除所有已下載的書", role: .destructive) { confirmClear = true }
                        .disabled(store.local.isEmpty)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if urlChanged {
                            store.setCatalogURL(urlText)
                            Task { await store.sync() }
                        }
                        dismiss()
                    }
                }
            }
            .confirmationDialog("刪除所有已下載的書？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("刪除", role: .destructive) { store.removeAllDownloads() }
            } message: {
                Text("書還會留在書架上，需要時可以再下載。")
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(onScan: handleScan)
            }
            .sheet(isPresented: $showRemovePassword) {
                SecretUnlockView(mode: .remove)
                    .environment(vault)
            }
            .sheet(isPresented: $showPasswordSheet) {
                SecretUnlockView(mode: vault.hasPassword ? .change : .setup)
                    .environment(vault)
            }
            .onAppear { urlText = store.catalogURLString }
        }
    }

    private func handleScan(_ code: String) {
        if SetupLink.isWiFiCode(code) {
            scanMessage = "這是 Wi-Fi 的 QR Code。要連 Wi-Fi，請用 iPhone 內建的相機 App 掃描。"
            return
        }
        guard let catalog = SetupLink.catalogURL(from: code) else {
            scanMessage = "這個 QR Code 不是書單網址。"
            return
        }
        urlText = catalog
        store.setCatalogURL(catalog)
        Task { await store.sync() }
        scanMessage = "已換成新的書單，同步中…"
    }
}
