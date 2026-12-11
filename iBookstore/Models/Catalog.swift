import Foundation

/// 遠端書單（JSON）。格式說明見 README.md。
struct Catalog: Codable, Equatable {
    var name: String?
    var categories: [CatalogCategory]?
    var books: [RemoteBook]
}

struct CatalogCategory: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// 書單中的一本書。
struct RemoteBook: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var author: String?
    /// 對應 `CatalogCategory.id`；沒填就歸到「未分類」。
    var category: String?
    /// 版本號，例如 "1"、"1.2"、"2.0.1"。數字比較，"1.10" > "1.9"。
    var version: String
    /// 書檔網址，可以是絕對網址，也可以是相對於書單 JSON 的路徑。
    var url: String
    /// 用戶從後台上傳的 zip（server 不解開）。App 同步後直接下載這個檔。
    var zip: String?
    /// 封面圖片網址（選填，同樣可用相對路徑）。
    var cover: String?
    /// 副檔名，例如 "pdf"、"txt"、"epub"。沒填就從網址推斷。
    var format: String?
    /// 檔案大小（bytes，選填，用來在伺服器沒回傳長度時顯示進度）。
    var size: Int64?
    var summary: String?
    /// 設為 true 時這本書預設就放進秘密書櫃（未解鎖時完全看不到）。
    var secret: Bool?

    var categoryID: String { category ?? "" }
    var isMarkedSecretByCatalog: Bool { secret ?? false }

    enum CodingKeys: String, CodingKey {
        case id, title, author, category, version, url, zip, cover, format, size, summary, secret
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeLossyString(forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "（未命名）"
        author = try c.decodeIfPresent(String.self, forKey: .author)
        category = try c.decodeLossyString(forKey: .category)
        version = try c.decodeLossyString(forKey: .version) ?? "1"
        url = try c.decode(String.self, forKey: .url)
        zip = try c.decodeIfPresent(String.self, forKey: .zip)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        secret = try? c.decodeIfPresent(Bool.self, forKey: .secret)
    }

    /// 把相對路徑換成以書單網址為基準的絕對網址。
    func resolved(against base: URL) -> RemoteBook {
        var copy = self
        copy.url = Self.absolute(url, base: base) ?? url
        if let zip { copy.zip = Self.absolute(zip, base: base) }
        if let cover { copy.cover = Self.absolute(cover, base: base) }
        return copy
    }

    private static func absolute(_ string: String, base: URL) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(.urlQueryAllowed)) ?? trimmed
        let candidate = URL(string: trimmed, relativeTo: base) ?? URL(string: encoded, relativeTo: base)
        return candidate?.absoluteURL.absoluteString
    }

    /// 存檔用的副檔名。
    var isPDF: Bool { fileExtension == "pdf" }

    var fileExtension: String {
        if let format, !format.isEmpty { return format.lowercased() }
        let ext = URL(string: url)?.pathExtension.lowercased() ?? ""
        return ext.isEmpty ? "pdf" : ext
    }
}

/// 已下載到本機的狀態。保存下載當時的書籍資料，所以遠端移除後仍能顯示。
struct LocalBookState: Codable, Hashable {
    var book: RemoteBook
    var downloadedVersion: String
    var fileName: String
    var downloadedAt: Date
}

enum BookStatus: Equatable {
    /// 還沒下載，只在雲端。
    case remoteOnly
    /// 下載中，0...1。
    case downloading(Double)
    /// 已下載，是最新版。
    case downloaded
    /// 已下載，但遠端有新版本。
    case updateAvailable(String)
}

extension String {
    /// 以數字方式比較版本號，"1.10" 比 "1.9" 新。
    func isNewerVersion(than other: String) -> Bool {
        compare(other, options: [.numeric, .caseInsensitive]) == .orderedDescending
    }
}

private extension KeyedDecodingContainer {
    /// JSON 裡寫成字串或數字都接受。
    func decodeLossyString(forKey key: Key) throws -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
}
