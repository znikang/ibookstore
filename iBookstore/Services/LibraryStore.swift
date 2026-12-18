import CryptoKit
import Foundation
import Observation

/// 書架一個分類的區塊。
struct ShelfSection: Identifiable, Equatable {
    let id: String
    let name: String
    let books: [RemoteBook]
}

/// 書架的資料中心：同步遠端書單、下載 / 更新書檔、保存本機狀態。
@MainActor
@Observable
final class LibraryStore {
    static let defaultCatalogURL = "https://raw.githubusercontent.com/znikang/ibookstore/main/sample/books.json"
    private static let catalogURLKey = "catalogURL"

    private(set) var catalogURLString: String
    private(set) var catalog: Catalog? = nil
    private(set) var local: [String: LocalBookState] = [:]
    private(set) var progress: [String: Double] = [:]
    private(set) var lastSync: Date? = nil
    private(set) var isSyncing = false
    var errorMessage: String? = nil

    let vault: SecretVault

    init(vault: SecretVault) {
        self.vault = vault
        self.catalogURLString = UserDefaults.standard.string(forKey: Self.catalogURLKey) ?? Self.defaultCatalogURL
        loadSnapshot()
    }

    // MARK: - 書單網址

    func setCatalogURL(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != catalogURLString else { return }
        catalogURLString = trimmed
        UserDefaults.standard.set(trimmed, forKey: Self.catalogURLKey)
        catalog = nil
        saveSnapshot()
    }

    // MARK: - 書籍清單

    /// 遠端書單 + 遠端已移除但本機還留著的書。
    var allBooks: [RemoteBook] {
        var result = catalog?.books ?? []
        let remoteIDs = Set(result.map(\.id))
        let orphans = local.values
            .filter { !remoteIDs.contains($0.book.id) }
            .sorted { $0.downloadedAt < $1.downloadedAt }
            .map(\.book)
        result.append(contentsOf: orphans)
        return result
    }

    /// 這本書是否在秘密書櫃中（家長手動鎖定，或書單標記 secret）。
    func isSecret(_ book: RemoteBook) -> Bool {
        vault.isLocked(book.id) || book.isMarkedSecretByCatalog
    }

    /// 目前畫面上可以看到的書。未解鎖時秘密書完全不出現。
    var visibleBooks: [RemoteBook] {
        if vault.isUnlocked { return allBooks }
        return allBooks.filter { !isSecret($0) }
    }

    /// 依分類分組的書架。分類順序跟書單一致，沒定義的分類排在後面。
    var sections: [ShelfSection] {
        let books = visibleBooks
        var grouped: [String: [RemoteBook]] = [:]
        for book in books { grouped[book.categoryID, default: []].append(book) }

        var ordered: [CatalogCategory] = (catalog?.categories ?? []).filter { grouped[$0.id] != nil }
        let known = Set(ordered.map(\.id))
        let extra = grouped.keys.filter { !known.contains($0) }.sorted { lhs, rhs in
            if lhs.isEmpty { return false }   // 未分類放最後
            if rhs.isEmpty { return true }
            return lhs < rhs
        }
        ordered += extra.map { CatalogCategory(id: $0, name: $0.isEmpty ? "未分類" : $0) }

        // 同一個分類 id 在書單中重複出現時只保留第一個
        var seen = Set<String>()
        return ordered.compactMap { category in
            guard seen.insert(category.id).inserted, let list = grouped[category.id] else { return nil }
            return ShelfSection(id: category.id, name: category.name, books: list)
        }
    }

    var downloadedVisibleCount: Int {
        visibleBooks.filter { local[$0.id] != nil }.count
    }

    func status(of book: RemoteBook) -> BookStatus {
        if let p = progress[book.id] { return .downloading(p) }
        guard let state = local[book.id] else { return .remoteOnly }
        if let remote = remoteBook(id: book.id), remote.version.isNewerVersion(than: state.downloadedVersion) {
            return .updateAvailable(remote.version)
        }
        return .downloaded
    }

    func downloadedVersion(of id: String) -> String? { local[id]?.downloadedVersion }

    func fileURL(for id: String) -> URL? {
        guard let state = local[id] else { return nil }
        let url = Self.booksDirectory.appendingPathComponent(state.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func remoteBook(id: String) -> RemoteBook? {
        catalog?.books.first { $0.id == id }
    }

    // MARK: - 同步

    /// 同一時間只讓一個真正的網路請求在跑；重疊進來的呼叫（例如下拉更新剛好撞上
    /// App 一打開就自動觸發的那次同步）改成一起等同一個結果，而不是默默被擋掉什麼
    /// 都沒做——以前那樣會讓下拉的轉圈圈動畫跑完，但其實這次同步根本沒真的打到伺服器。
    private var syncTask: Task<Void, Never>? = nil

    func sync() async {
        if let existing = syncTask {
            await existing.value
            return
        }
        let task = Task { await performSync() }
        syncTask = task
        await task.value
        syncTask = nil
    }

    private func performSync() async {
        guard let fullURL = URL(string: catalogURLString), let scheme = fullURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else {
            errorMessage = "書單網址無效，請到設定頁確認。"
            return
        }
        // 網址 # 後面的 k=… 是書單的解密金鑰，不會送到伺服器
        let key = CatalogCrypto.key(from: fullURL)
        let url = CatalogCrypto.stripFragment(fullURL)
        isSyncing = true
        defer { isSyncing = false }

        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Downloader.DownloadError.http(http.statusCode)
            }
            let json = try CatalogCrypto.decryptIfNeeded(data, key: key)
            var fetched = try JSONDecoder().decode(Catalog.self, from: json)
            var seen = Set<String>()
            fetched.books = fetched.books
                .filter { seen.insert($0.id).inserted }   // 去除重複 id
                .map { $0.resolved(against: url) }
            // 使用者在同步期間改了網址就丟棄這次結果
            guard fullURL.absoluteString == catalogURLString else { return }
            catalog = fetched
            lastSync = .now
            saveSnapshot()
        } catch let error as CatalogCrypto.CryptoError {
            errorMessage = error.message
        } catch is DecodingError {
            errorMessage = "書單格式錯誤，無法解析 JSON。"
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            errorMessage = "同步失敗：\(error.localizedDescription)"
        }
    }

    // MARK: - 下載 / 更新

    /// 下載或更新到遠端最新版。
    func download(_ book: RemoteBook) async {
        let id = book.id
        guard progress[id] == nil else { return }
        let target = remoteBook(id: id) ?? book
        guard let url = URL(string: target.url) else {
            errorMessage = "「\(book.title)」的下載網址無效。"
            return
        }

        progress[id] = 0
        defer { progress[id] = nil }

        do {
            let tmp = try await Downloader.shared.download(from: url, expectedSize: target.size) { [weak self] value in
                Task { @MainActor in
                    guard let self, self.progress[id] != nil else { return }
                    self.progress[id] = value
                }
            }
            let fm = FileManager.default
            let fileName = Self.fileName(for: target)
            let destination = Self.booksDirectory.appendingPathComponent(fileName)
            if let old = local[id], old.fileName != fileName {
                try? fm.removeItem(at: Self.booksDirectory.appendingPathComponent(old.fileName))
            }
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: tmp, to: destination)
            Self.protect(destination)

            local[id] = LocalBookState(book: target,
                                       downloadedVersion: target.version,
                                       fileName: fileName,
                                       downloadedAt: .now)
            saveSnapshot()
        } catch {
            errorMessage = "「\(book.title)」下載失敗：\(error.localizedDescription)"
        }
    }


    func removeDownload(id: String) {
        guard let state = local.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: Self.booksDirectory.appendingPathComponent(state.fileName))
        saveSnapshot()
    }

    func removeAllDownloads() {
        for id in Array(local.keys) where progress[id] == nil {
            removeDownload(id: id)
        }
    }

    // MARK: - 儲存

    private struct Snapshot: Codable {
        var catalogURL: String?
        var catalog: Catalog?
        var lastSync: Date?
        var local: [String: LocalBookState]
    }

    private static var baseDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static var booksDirectory: URL {
        let dir = baseDirectory.appendingPathComponent("Books", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            protect(dir)
        }
        return dir
    }

    private static var snapshotURL: URL { baseDirectory.appendingPathComponent("library.json") }

    private func loadSnapshot() {
        guard let data = try? Data(contentsOf: Self.snapshotURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        // 書單快取只在網址相同時沿用
        if snapshot.catalogURL == nil || snapshot.catalogURL == catalogURLString {
            catalog = snapshot.catalog
            lastSync = snapshot.lastSync
        }
        // 檔案已不存在的紀錄直接丟掉
        local = snapshot.local.filter { _, state in
            FileManager.default.fileExists(atPath: Self.booksDirectory.appendingPathComponent(state.fileName).path)
        }
    }

    private func saveSnapshot() {
        let snapshot = Snapshot(catalogURL: catalogURLString, catalog: catalog, lastSync: lastSync, local: local)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: Self.snapshotURL, options: [.atomic, .completeFileProtection])
    }

    private static func fileName(for book: RemoteBook) -> String {
        let safe: (String) -> String = { value in
            value.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "_" }.joined()
        }
        // 檔名含版本號，避免預覽沿用舊版快取
        return "\(safe(book.id))_v\(safe(book.version)).\(book.fileExtension)"
    }

    /// 書檔不進 iCloud 備份（隨時可重新下載），並在裝置鎖定時加密。
    private static func protect(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    }
}

// MARK: - 書單加密

/// 伺服器可以把 books.json 加密（AES-256-GCM），金鑰放在書單網址的 #k=… 裡。
/// 加密的書單長這樣：{"format":"ibookstore-encrypted-v1","data":"<base64(nonce ‖ 密文 ‖ tag)>"}
/// 沒加密的一般 JSON 書單照舊讀取。
enum CatalogCrypto {
    static let format = "ibookstore-encrypted-v1"

    enum CryptoError: Error {
        case missingKey, badKey

        var message: String {
            switch self {
            case .missingKey: return "這份書單已加密，請用後台「設定卡 QR」重新掃描設定。"
            case .badKey: return "書單解密失敗：金鑰不對，請用後台「設定卡 QR」重新掃描設定。"
            }
        }
    }

    private struct Envelope: Decodable {
        let format: String
        let data: String
    }

    /// 從網址的 fragment（#k=…）取出 32 bytes 金鑰。
    static func key(from url: URL) -> SymmetricKey? {
        guard let fragment = url.fragment else { return nil }
        for part in fragment.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0] == "k", let bytes = base64URLDecode(String(pair[1])),
                  bytes.count == 32 else { continue }
            return SymmetricKey(data: bytes)
        }
        return nil
    }

    static func stripFragment(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.fragment != nil else { return url }
        c.fragment = nil
        return c.url ?? url
    }

    /// 是加密書單就解密，不是就原樣回傳。
    static func decryptIfNeeded(_ data: Data, key: SymmetricKey?) throws -> Data {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.format == format else { return data }
        guard let key else { throw CryptoError.missingKey }
        guard let combined = Data(base64Encoded: envelope.data),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key) else { throw CryptoError.badKey }
        return plain
    }

    private static func base64URLDecode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}
