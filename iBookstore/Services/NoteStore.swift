import Foundation
import PencilKit

/// 頁面上的便利貼。座標是 PDF 頁面座標（point），跟縮放無關。
struct Sticky: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var page: Int
    var x: Double
    var y: Double
    var text: String
    var updated = Date()
}

/// 某個版本留下的筆記摘要（筆記頁面用）
struct VersionNotes: Identifiable, Hashable {
    var version: String
    var inkPages: [Int]
    var stickies: [Sticky]
    var id: String { version }
    var isEmpty: Bool { inkPages.isEmpty && stickies.isEmpty }
}

/// 筆記只存在這台裝置：
///
///     Library/Notes/<書>/text.txt              ← 整本書一份文字筆記（不分版本）
///     Library/Notes/<書>/v<版本>/ink/<頁>.drawing  ← 手寫（PencilKit）
///     Library/Notes/<書>/v<版本>/stickies.json  ← 便利貼
///     Library/Notes/<書>/v<版本>/state.json     ← 上次讀到哪一頁
///
/// 手寫和便利貼跟頁面位置綁在一起，所以依版本分開存；書更新後舊版的筆記保留但不搬到新版。
/// 刪除下載不會刪筆記。
enum NoteStore {
    // MARK: - 文字筆記

    static func text(bookID: String) -> String {
        (try? String(contentsOf: textURL(bookID), encoding: .utf8)) ?? ""
    }

    static func saveText(_ text: String, bookID: String) {
        let url = textURL(bookID)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            write(Data(text.utf8), to: url)
        }
    }

    // MARK: - 手寫

    static func drawing(bookID: String, version: String, page: Int) -> PKDrawing? {
        guard let data = try? Data(contentsOf: inkURL(bookID, version, page)) else { return nil }
        return try? PKDrawing(data: data)
    }

    static func saveDrawing(_ drawing: PKDrawing, bookID: String, version: String, page: Int) {
        let url = inkURL(bookID, version, page)
        if drawing.strokes.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            write(drawing.dataRepresentation(), to: url)
        }
    }

    static func inkPages(bookID: String, version: String) -> [Int] {
        let dir = versionDir(bookID, version).appendingPathComponent("ink", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { name in
            name.hasSuffix(".drawing") ? Int(name.dropLast(".drawing".count)) : nil
        }.sorted()
    }

    // MARK: - 便利貼

    static func stickies(bookID: String, version: String) -> [Sticky] {
        guard let data = try? Data(contentsOf: stickiesURL(bookID, version)),
              let list = try? JSONDecoder().decode([Sticky].self, from: data) else { return [] }
        return list.sorted { ($0.page, $0.y) < ($1.page, $1.y) }
    }

    static func saveStickies(_ stickies: [Sticky], bookID: String, version: String) {
        let url = stickiesURL(bookID, version)
        if stickies.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else if let data = try? JSONEncoder().encode(stickies) {
            write(data, to: url)
        }
    }

    // MARK: - 閱讀位置

    static func lastPage(bookID: String, version: String) -> Int {
        guard let data = try? Data(contentsOf: stateURL(bookID, version)),
              let state = try? JSONDecoder().decode([String: Int].self, from: data) else { return 0 }
        return state["page"] ?? 0
    }

    static func saveLastPage(_ page: Int, bookID: String, version: String) {
        if let data = try? JSONEncoder().encode(["page": page]) { write(data, to: stateURL(bookID, version)) }
    }

    // MARK: - 各版本

    /// 有手寫或便利貼的所有版本（新到舊）
    static func versions(bookID: String) -> [VersionNotes] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bookDir(bookID).path)) ?? []
        return names.filter { $0.hasPrefix("v") }
            .map { decodeVersion(String($0.dropFirst())) }
            .map { VersionNotes(version: $0, inkPages: inkPages(bookID: bookID, version: $0),
                                stickies: stickies(bookID: bookID, version: $0)) }
            .filter { !$0.isEmpty }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }

    static func deleteVersion(bookID: String, version: String) {
        try? FileManager.default.removeItem(at: versionDir(bookID, version))
    }

    static func hasNotes(bookID: String) -> Bool {
        !text(bookID: bookID).isEmpty || !versions(bookID: bookID).isEmpty
    }

    // MARK: - 路徑

    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library/Notes", isDirectory: true)
    }

    /// 書 id、版本號轉成安全的資料夾名稱（可還原）
    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: ".-_"))) ?? s
    }
    private static func decodeVersion(_ s: String) -> String { s.removingPercentEncoding ?? s }

    private static func bookDir(_ id: String) -> URL { root.appendingPathComponent(encode(id), isDirectory: true) }
    private static func versionDir(_ id: String, _ v: String) -> URL {
        bookDir(id).appendingPathComponent("v" + encode(v), isDirectory: true)
    }
    private static func textURL(_ id: String) -> URL { bookDir(id).appendingPathComponent("text.txt") }
    private static func inkURL(_ id: String, _ v: String, _ page: Int) -> URL {
        versionDir(id, v).appendingPathComponent("ink/\(page).drawing")
    }
    private static func stickiesURL(_ id: String, _ v: String) -> URL { versionDir(id, v).appendingPathComponent("stickies.json") }
    private static func stateURL(_ id: String, _ v: String) -> URL { versionDir(id, v).appendingPathComponent("state.json") }

    private static func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
