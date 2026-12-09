import SwiftUI

@main
struct iBookstoreApp: App {
    // App 只會建立一次，直接用常數持有即可。
    // （不用 `_store = State(initialValue:)`：Xcode 27 的 @State 改成 macro 後，這種寫法不保證能編譯。）
    private let vault: SecretVault
    private let store: LibraryStore
    @State private var updater = AppUpdateChecker()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let vault = SecretVault()
        self.vault = vault
        self.store = LibraryStore(vault: vault)
    }

    var body: some Scene {
        WindowGroup {
            ShelfView()
                .environment(store)
                .environment(vault)
                .environment(updater)
        }
        .onChange(of: scenePhase) { _, phase in
            // 離開前景（切 App、回主畫面、鎖螢幕）就立刻鎖回去，
            // 也避免多工切換畫面的截圖露出秘密書。
            if phase != .active { vault.lock() }
            // 回到前景時檢查 App Store 有沒有新版（最多半天查一次）
            if phase == .active { Task { await updater.check() } }
        }
    }
}
