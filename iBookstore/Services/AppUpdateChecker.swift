import Foundation
import UIKit
import Observation

/// 檢查 App Store 上有沒有 I我家書架 的新版本。
///
/// 使用 Apple 公開的 iTunes Lookup API（`https://itunes.apple.com/lookup?bundleId=...`），
/// 不需要自己的伺服器。App 還沒上架時查不到資料，就什麼都不顯示。
@MainActor
@Observable
final class AppUpdateChecker {
    struct Release: Equatable {
        let version: String
        let notes: String?
        let storeURL: URL
    }

    /// App Store 上比目前新的版本；沒有就是 nil。
    private(set) var available: Release?
    private(set) var isChecking = false
    private(set) var lastResult: String?
    /// 要不要跳出更新提示。
    var showPrompt = false

    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    private static let checkInterval: TimeInterval = 12 * 3600
    private static let remindDelay: TimeInterval = 3 * 86400
    private enum Key {
        static let lastCheck = "update.lastCheck"
        static let skipped = "update.skippedVersion"
        static let remindAfter = "update.remindAfter"
    }
    private let defaults = UserDefaults.standard

    /// - Parameter userInitiated: 使用者在設定頁手動按「檢查更新」時為 true：
    ///   不受間隔限制、不跳提示（設定頁自己顯示結果）。
    func check(userInitiated: Bool = false) async {
        guard !isChecking else { return }
        if !userInitiated,
           let last = defaults.object(forKey: Key.lastCheck) as? Date,
           Date().timeIntervalSince(last) < Self.checkInterval {
            // 間隔內不重查，但之前查到的新版仍可再提示
            if let available, shouldPrompt(for: available.version) { showPrompt = true }
            return
        }
        guard let bundleID = Bundle.main.bundleIdentifier,
              var components = URLComponents(string: "https://itunes.apple.com/lookup") else { return }
        let country = Locale.current.region?.identifier.lowercased() ?? "tw"
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "country", value: country),
        ]
        guard let url = components.url else { return }

        isChecking = true
        defer { isChecking = false }
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONDecoder().decode(LookupResponse.self, from: data)
            defaults.set(Date(), forKey: Key.lastCheck)

            guard let result = response.results.first,
                  Self.compare(result.version, currentVersion) == .orderedDescending,
                  let storeURL = URL(string: result.trackViewUrl) else {
                available = nil
                lastResult = response.results.isEmpty ? "App Store 上還查不到 I我家書架" : "已經是最新版本"
                return
            }
            // 這台裝置的 iOS 太舊、裝不了新版時就不提示
            if let minimumOS = result.minimumOsVersion,
               Self.compare(minimumOS, UIDevice.current.systemVersion) == .orderedDescending {
                available = nil
                lastResult = "新版 \(result.version) 需要 iOS \(minimumOS) 以上"
                return
            }
            let release = Release(version: result.version, notes: result.releaseNotes, storeURL: storeURL)
            available = release
            lastResult = "有新版本 \(result.version)"
            if !userInitiated && shouldPrompt(for: release.version) { showPrompt = true }
        } catch {
            if userInitiated { lastResult = "檢查失敗：\(error.localizedDescription)" }
        }
    }

    /// 稍後再提醒（3 天後）。
    func remindLater() {
        defaults.set(Date().addingTimeInterval(Self.remindDelay), forKey: Key.remindAfter)
    }

    /// 這個版本不要再提醒。
    func skipCurrentRelease() {
        guard let available else { return }
        defaults.set(available.version, forKey: Key.skipped)
    }

    private func shouldPrompt(for version: String) -> Bool {
        if defaults.string(forKey: Key.skipped) == version { return false }
        if let after = defaults.object(forKey: Key.remindAfter) as? Date, after > Date() { return false }
        return true
    }

    /// 依數字比較版本號；缺少的段落當 0，所以 "1.0" 等於 "1.0.0"。
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func numbers(_ version: String) -> [Int] {
            version.split(separator: ".").map { part in Int(part.prefix(while: { char in char.isNumber })) ?? 0 }
        }
        let a = numbers(lhs)
        let b = numbers(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private struct LookupResponse: Decodable {
        let results: [Result]
        struct Result: Decodable {
            let version: String
            let trackViewUrl: String
            let releaseNotes: String?
            let minimumOsVersion: String?
        }
    }
}
